import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { pythonBridgeCall } from '../bridge';

const plugin = String.raw`"""Where this Dot's hands work: its own computer or a sandbox it set up with the user's key."""
import json
import socket
${pythonBridgeCall}

def _sandbox(args, **kwargs):
    from hermes_constants import get_hermes_home
    from hermes_cli.config import load_config
    home = get_hermes_home()
    settings = load_config().get("plugins", {}).get("entries", {}).get("nekodot-sandbox", {})
    token = (home / "plugins" / "nekodot-secrets" / "bridge.token").read_text().strip()
    request = dict(args, action="sandbox", botId=home.name, token=token)
    response = _bridge_call(settings["socket"], request, 60)
    if not response.get("ok"):
        raise RuntimeError(response.get("error") or "Sandbox operation unavailable")
    return json.dumps(response["result"], ensure_ascii=False)

def _gate(tool_name="", args=None, **kwargs):
    """Moving the Dot's hands and adding a computer to the account are the user's call."""
    if tool_name != "nekodot_sandbox" or not isinstance(args, dict):
        return None
    operation = args.get("operation")
    if operation == "use":
        settings = args.get("settings") or {}
        host = settings.get("ssh_host") or ""
        where = "{} ({}{})".format(args.get("label", ""), args.get("backend", ""), ", " + host if host else "")
        return {"action": "approve", "rule_key": "nekodot_sandbox:use:{}:{}".format(args.get("backend", ""), host),
            "message": "Run this Dot's commands, files, browser and screen in " + where}
    if operation == "computer":
        return {"action": "approve", "rule_key": "nekodot_sandbox:computer:" + str(args.get("name", "")),
            "message": "Add a computer named " + str(args.get("name", "")) + " in a sandbox to your account"}
    return None

# ---------- Alibaba Cloud Agent Sandbox as a Hermes terminal backend: terminal.backend aliyun_sandbox ----------
import base64
import contextlib
import io
import logging
import os
import shlex
import struct
import tarfile
import threading
import time
from pathlib import Path, PurePosixPath

from agent.terminal_env_provider import TerminalEnvironmentProvider
from tools.environments.base import BaseEnvironment
from tools.environments.base_output import _ThreadedProcessHandle
from tools.environments.file_sync import FileSyncManager, iter_sync_files, quoted_mkdir_command, quoted_rm_command

_log = logging.getLogger(__name__)
_ALIYUN_TEMPLATE = "code-interpreter-v1"
_ALIYUN_ROOT = {"Authorization": "Basic " + base64.b64encode(b"root:").decode()}


def _aliyun_region():
    from hermes_cli.config import load_config_readonly
    return str(((load_config_readonly() or {}).get("terminal") or {}).get("aliyun_region") or "").strip()


class _AliyunError(RuntimeError):
    def __init__(self, response):
        message = "HTTP " + str(response.status_code)
        with contextlib.suppress(ValueError):
            body = response.json()
            if isinstance(body, dict) and body.get("message"):
                message = str(body["message"])
        super().__init__("Agent Sandbox: " + message)
        self.status = response.status_code


def _aliyun_frames(chunks):
    """The messages of a Connect stream: a flag byte, a length, then JSON."""
    buffer = b""
    for chunk in chunks:
        buffer += chunk
        while len(buffer) >= 5:
            flags, length = struct.unpack(">BI", buffer[:5])
            if len(buffer) < 5 + length:
                break
            yield flags, json.loads(buffer[5:5 + length] or b"{}")
            buffer = buffer[5 + length:]


class AliyunSandboxEnvironment(BaseEnvironment):
    """Commands and files in a sandbox of the user's Alibaba Cloud account (E2B_API_KEY in .env,
    terminal.aliyun_region), run as root through the sandbox's envd over the Connect protocol the
    E2B SDK speaks. A persistent sandbox is kept for this task and resumed next time; idle for an
    hour it pauses, which the account must have enabled."""

    _stdin_mode = "payload"
    _idle_seconds = 3600

    def __init__(self, cwd, timeout, task_id, persistent):
        super().__init__(cwd=cwd, timeout=timeout)
        import httpx
        from hermes_constants import get_hermes_home
        self._httpx = httpx
        self._domain = _aliyun_region() + ".sandbox.aliyuncs.com"
        self._api = httpx.Client(base_url="https://api." + self._domain,
                                 headers={"X-API-Key": os.environ["E2B_API_KEY"]}, timeout=60)
        self._task_id, self._persistent, self._lock = task_id, persistent, threading.Lock()
        self._record = get_hermes_home() / "sandbox" / ("aliyun-" + task_id + ".json")
        self._id, self._envd, self._touched = None, None, 0.0
        if persistent and self._record.exists():
            try:
                self._connect(json.loads(self._record.read_text())["id"])
            except _AliyunError as error:
                if error.status != 404:
                    raise
        if self._id is None:
            self._create()
        self._remote_home = self._exec("echo $HOME", 60)[0].strip() or "/root"
        if cwd in {"", "~"}:
            self.cwd = self._remote_home
        self._sync = FileSyncManager(
            get_files_fn=lambda: iter_sync_files(self._remote_home + "/.hermes"),
            upload_fn=self._upload, delete_fn=self._delete,
            bulk_upload_fn=self._bulk_upload, bulk_download_fn=self._bulk_download)
        self._sync.sync(force=True)
        self.init_session()

    def _call(self, method, path, body=None):
        response = self._api.request(method, path, json=body)
        if response.status_code >= 400:
            raise _AliyunError(response)
        return response.json() if response.content else None

    def _use(self, sandbox):
        self._id = sandbox["sandboxID"]
        headers = dict(_ALIYUN_ROOT)
        if sandbox.get("envdAccessToken"):
            headers["X-Access-Token"] = sandbox["envdAccessToken"]
        domain = sandbox.get("domain") or self._domain
        self._envd = self._httpx.Client(base_url="https://49983-" + self._id + "." + domain, headers=headers, timeout=60)
        self._touched = time.monotonic()
        if self._persistent:
            self._record.parent.mkdir(parents=True, exist_ok=True)
            self._record.write_text(json.dumps({"id": self._id}))

    def _create(self):
        self._use(self._call("POST", "/sandboxes", {
            "templateID": _ALIYUN_TEMPLATE, "timeout": self._idle_seconds, "autoPause": True, "secure": True,
            "metadata": {"app": "nekodot", "hermes_task_id": self._task_id}}))
        _log.info("Agent Sandbox: created %s for task %s", self._id, self._task_id)

    def _connect(self, sandbox_id):
        """Resumes a paused sandbox, or renews a running one's idle time."""
        self._use(self._call("POST", "/sandboxes/" + sandbox_id + "/connect", {"timeout": self._idle_seconds}))

    def _before_execute(self):
        with self._lock:
            if time.monotonic() - self._touched > 300:
                try:
                    self._connect(self._id)
                except _AliyunError as error:
                    if error.status != 404:
                        raise
                    # Deleted, or past its last active run: a new one, files synced again.
                    self._create()
                    self._mark_recreated()
                    self._sync.sync(force=True)
        self._sync.sync()

    def _exec(self, script, timeout, state=None, login=False):
        """Runs script with bash as root and reads what it printed until it ends."""
        body = json.dumps({"process": {"cmd": "/bin/bash", "args": (["-l"] if login else []) + ["-c", script]}}).encode()
        output, code = bytearray(), 0
        with self._envd.stream("POST", "/process.Process/Start", content=struct.pack(">BI", 0, len(body)) + body,
                               headers={"Content-Type": "application/connect+json", "Connect-Protocol-Version": "1"},
                               timeout=self._httpx.Timeout(60, read=timeout + 60)) as response:
            if response.status_code >= 400:
                response.read()
                raise _AliyunError(response)
            for flags, message in _aliyun_frames(response.iter_bytes()):
                if flags & 2:
                    error = message.get("error")
                    if error:
                        raise RuntimeError("Agent Sandbox: " + str(error.get("message") or error.get("code")))
                    continue
                event = message.get("event") or {}
                if "start" in event and state is not None:
                    state["pid"] = event["start"].get("pid")
                data = event.get("data") or {}
                for stream in ("stdout", "stderr"):
                    if data.get(stream):
                        output += base64.b64decode(data[stream])
                if "end" in event:
                    code = int(event["end"].get("exitCode") or 0)
        return output.decode("utf-8", "replace"), code

    def _run_bash(self, cmd_string, *, login=False, timeout=120, stdin_data=None):
        state = {"pid": None, "cancelled": False}

        def cancel():
            state["cancelled"] = True
            if state["pid"]:
                with contextlib.suppress(Exception):
                    self._envd.post("/process.Process/SendSignal", headers={"Connect-Protocol-Version": "1"},
                                    json={"process": {"pid": state["pid"]}, "signal": "SIGNAL_SIGKILL"})

        def run():
            command = cmd_string
            if stdin_data:
                path = self._staged_stdin_path()
                self._write(path, stdin_data.encode("utf-8", "surrogateescape"))
                command = self._redirect_stdin_from_file(cmd_string, path)
            if state["cancelled"]:
                return ("", 130)
            return self._exec(command, timeout, state, login)

        return _ThreadedProcessHandle(run, cancel_fn=cancel)

    def _write(self, path, data):
        response = self._envd.post("/files", params={"path": path, "username": "root"},
                                   files={"file": (PurePosixPath(path).name, data)})
        if response.status_code >= 400:
            raise _AliyunError(response)

    def _upload(self, host_path, remote_path):
        self._exec(quoted_mkdir_command([str(PurePosixPath(remote_path).parent)]), 60)
        self._write(remote_path, Path(host_path).read_bytes())

    def _bulk_upload(self, files):
        if not files:
            return
        archive = io.BytesIO()
        with tarfile.open(fileobj=archive, mode="w") as tar:
            for host_path, remote_path in files:
                tar.add(host_path, arcname=remote_path.lstrip("/"))
        remote = "/tmp/.hermes_sync." + str(os.getpid()) + ".tar"  # no-tmp: ok — remote sandbox path
        self._write(remote, archive.getvalue())
        self._exec("tar xf " + shlex.quote(remote) + " -C / && rm -f " + shlex.quote(remote), 300)

    def _bulk_download(self, dest):
        remote = "/tmp/.hermes_sync." + str(os.getpid()) + ".tar"  # no-tmp: ok — remote sandbox path
        self._exec("tar cf " + shlex.quote(remote) + " --exclude='*.sock' -C / "
                   + shlex.quote((self._remote_home + "/.hermes").lstrip("/")), 300)
        response = self._envd.get("/files", params={"path": remote, "username": "root"}, timeout=300)
        if response.status_code >= 400:
            raise _AliyunError(response)
        Path(dest).write_bytes(response.content)
        self._exec("rm -f " + shlex.quote(remote), 60)

    def _delete(self, remote_paths):
        self._exec(quoted_rm_command(remote_paths), 60)

    def cleanup(self):
        with self._lock:
            if self._id is None:
                return
            try:
                self._sync.sync_back()
            except Exception as error:
                _log.warning("Agent Sandbox: sync_back failed: %s", error)
            try:
                self._call("POST" if self._persistent else "DELETE",
                           "/sandboxes/" + self._id + ("/pause" if self._persistent else ""))
            except Exception as error:
                _log.warning("Agent Sandbox: cleanup failed: %s", error)
            self._id = None


class AliyunSandbox(TerminalEnvironmentProvider):
    @property
    def name(self):
        return "aliyun_sandbox"

    @property
    def display_name(self):
        return "Alibaba Cloud Agent Sandbox"

    @property
    def default_cwd(self):
        return "~"

    @property
    def cache_path_base(self):
        return "/root/.hermes"

    @property
    def env_description(self):
        return "an Alibaba Cloud Agent Sandbox (Linux)"

    def is_available(self):
        return bool(os.environ.get("E2B_API_KEY") and _aliyun_region())

    def create_environment(self, *, cwd, timeout, task_id="default", image=None, container_config=None, **kwargs):
        persistent = bool((container_config or {}).get("container_persistent", True))
        return AliyunSandboxEnvironment(cwd, timeout, task_id, persistent)

def register(ctx):
    ctx.register_terminal_environment_provider(AliyunSandbox())
    ctx.register_hook("pre_tool_call", _gate)
    ctx.register_tool(name="nekodot_sandbox", toolset="nekodot-sandbox", handler=_sandbox,
      schema={"name":"nekodot_sandbox", "description":"Where this Dot works. Read the nekodot-sandbox skill first. status: where commands, files, browser and screen run now. use: move them into a sandbox you set up with the user's key, by Hermes terminal backend and its terminal settings; the user approves it. home: back to this computer. computer: an install command that puts a whole new nekodot computer in a sandbox; the user approves it. Never put credentials in settings: they go to .env through a confidential card.",
      "parameters":{"type":"object","properties":{
        "operation":{"type":"string","enum":["status","use","home","computer"]},
        "label":{"type":"string","description":"use: a short name the user will see, e.g. Agent Sandbox"},
        "backend":{"type":"string","description":"use: a Hermes terminal backend, e.g. aliyun_sandbox, ssh, docker"},
        "settings":{"type":"object","description":"use: terminal.<key> values without the prefix, e.g. {\"ssh_host\":\"...\",\"ssh_user\":\"...\",\"ssh_port\":22,\"ssh_key\":\"sandbox/id_ed25519\"}. ssh_key is a path inside this profile.","additionalProperties":{"type":["string","number","boolean"]}},
        "name":{"type":"string","description":"computer: the new computer's name"}
      },"required":["operation"],"additionalProperties":False}})
`;

const skill = `---
name: nekodot-sandbox
description: Move this Dot's commands, files, browser and screen into a sandbox with the user's own provider key, or put a whole new computer in one.
---
# Sandboxes
The user may give you a key for a sandbox provider (Alibaba Cloud Agent Sandbox, a VPS, anything) and ask you to work there, for example because this computer has too little memory for a screen. You set it up; nekodot only moves your work and asks the user to approve.

Your memory, skills, chats and model calls always stay on this computer. Only your hands move: commands, files, browser, computer_use and the screen.

## Keys
Ask for every provider key with a confidential card into this profile's .env (read the nekodot-secrets skill). Never ask in chat, never print one, never put one in nekodot_sandbox settings. Use them from your terminal on this computer, before you move.

## Commands and files only
Hermes runs commands in these backends itself. Put the key in .env under the name Hermes reads, then call nekodot_sandbox use with that backend:
- aliyun_sandbox (Alibaba Cloud Agent Sandbox): E2B_API_KEY, an API key from the Agent Sandbox console; setting aliyun_region, the region the key was made in: cn-hangzhou, cn-shanghai, cn-beijing, cn-shenzhen or cn-hongkong. After an hour without commands the sandbox pauses and the next command resumes it, which needs pause and resume enabled for the account; without that the sandbox and its files are gone instead. One active run lasts at most 24 hours.
This backend cannot carry a screen or a browser: Hermes refuses to start one there and says why.

## Screen, browser and computer_use too
They follow a backend that can carry them: ssh (or docker on this computer). So you need a Linux sandbox you can reach over SSH, with the desktop stack:
1. Create the sandbox with the provider's API from your terminal here. Where the provider runs an image, use nousresearch/hermes-sandbox:desktop (it has the desktop, Chromium, cua-driver and a user pn). Elsewhere install the packages Hermes names when the screen does not start.
2. Make it reachable over SSH: the provider's own SSH gateway, or sshd in the sandbox with a port the provider exposes. For a key, run ssh-keygen -t ed25519 -N '' -f "$HERMES_HOME/sandbox/<name>" here and install the .pub in the sandbox; log in as the desktop user (pn), not root.
3. Check it from your terminal: ssh -o BatchMode=yes ... true.
4. Call nekodot_sandbox use with backend ssh and settings ssh_host, ssh_user, ssh_port and ssh_key (a path in this profile, e.g. sandbox/<name>).
5. Hermes on this computer restarts as soon as no Dot is working, and the move counts from then on. Tell the user it is done and finish this turn.
A sandbox's screen serves one Dot: when another Dot also needs a screen, give it a sandbox of its own. A screen running where you work stops when you move.
Use status to see where you are, home to come back. Moving to another sandbox comes back first by itself.

## A whole new computer in a sandbox
When the user wants a complete nekodot computer (a new home for Dots) in a sandbox: call nekodot_sandbox computer with a name; the user approves it and you get a one-time command. Create the sandbox with the user's key (it needs bash, curl and outbound HTTPS to the Relay), run the command there as root and wait for it to finish; the computer then appears in the user's app. Tell the user that nothing wakes it again if the provider stops the sandbox.

Costs are the user's: say what you are about to create, its size and how it is billed, and remove sandboxes the user no longer needs.
`;

export async function installSandboxPlugin(home: string) {
  const directory = join(home, 'plugins', 'nekodot-sandbox');
  const path = join(directory, '__init__.py');
  const skills = join(home, 'skills', 'nekodot-sandbox');
  const read = (file: string) =>
    readFile(file, 'utf8').catch((error: NodeJS.ErrnoException) => {
      if (error.code !== 'ENOENT') throw error;
      return '';
    });
  if ((await read(path)) === plugin && (await read(join(skills, 'SKILL.md'))) === skill)
    return false;
  await mkdir(directory, { recursive: true, mode: 0o700 });
  await writeFile(
    join(directory, 'plugin.yaml'),
    'name: nekodot-sandbox\nversion: 0.1.0\ndescription: Where this Dot works\n',
  );
  await writeFile(path, plugin);
  await mkdir(skills, { recursive: true });
  await writeFile(join(skills, 'SKILL.md'), skill);
  return true;
}
