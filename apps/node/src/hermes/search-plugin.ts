import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

/** Model Studio's WebSearch MCP, called with the key of the Model Studio source. */
export const bailianSearchUrl = 'https://dashscope.aliyuncs.com/api/v1/mcps/WebSearch/mcp';

const plugin = String.raw`"""Web search through Alibaba Cloud Model Studio's WebSearch MCP: web.search_backend bailian.
BAILIAN_SEARCH_KEY and BAILIAN_SEARCH_URL come from nekodot, from the Model Studio model source."""
import json
import logging

from plugins.web._common import BaseWebSearchProvider, provider_env, search_fail, search_ok, web_hit
from plugins.web.keyless_mcp import KeylessMCPError, _parse_mcp_body, _response_text

logger = logging.getLogger(__name__)


class BailianSearch(BaseWebSearchProvider):
    NAME = "bailian"
    DISPLAY_NAME = "Alibaba Cloud Model Studio search"
    KEY_ENV = "BAILIAN_SEARCH_KEY"

    def search(self, query, limit=5):
        import requests
        key, url = provider_env("BAILIAN_SEARCH_KEY"), provider_env("BAILIAN_SEARCH_URL")
        if not key or not url:
            return search_fail("Web search needs a Model Studio key in nekodot's model sources")
        payload = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
            "name": "bailian_web_search", "arguments": {"query": query, "count": max(1, min(int(limit), 10))}}}
        try:
            response = requests.post(url, json=payload, timeout=30, headers={
                "Authorization": "Bearer " + key, "Content-Type": "application/json",
                "Accept": "application/json, text/event-stream"})
            if response.status_code >= 400:
                return search_fail("Model Studio search failed: HTTP %d %s" % (
                    response.status_code, _response_text(response)[:300]))
            pages = json.loads(_parse_mcp_body(_response_text(response))).get("pages") or []
        except (requests.RequestException, KeylessMCPError, ValueError) as error:
            return search_fail("Model Studio search failed: " + str(error))
        rows = [web_hit(str(page.get("url", "")), str(page.get("title", "")), str(page.get("snippet", "")), i + 1)
                for i, page in enumerate(pages[:limit])]
        logger.info("Model Studio search %r: %d results", query, len(rows))
        return search_ok(rows)


def register(ctx):
    ctx.register_web_search_provider(BailianSearch())
`;

export async function installSearchPlugin(home: string) {
  const directory = join(home, 'plugins', 'nekodot-search');
  const path = join(directory, '__init__.py');
  const current = await readFile(path, 'utf8').catch((error: NodeJS.ErrnoException) => {
    if (error.code !== 'ENOENT') throw error;
    return '';
  });
  if (current === plugin) return false;
  await mkdir(directory, { recursive: true, mode: 0o700 });
  await writeFile(
    join(directory, 'plugin.yaml'),
    'name: nekodot-search\nversion: 0.1.0\ndescription: Web search through Model Studio\nkind: backend\nprovides_web_providers:\n  - bailian\n',
  );
  await writeFile(path, plugin);
  return true;
}
