import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'design.dart';

/// Fenced code and plain-text snippets share native selection and scrollbars.
class MessageCodeBlock extends StatefulWidget {
  final String text;
  final Color? color;
  const MessageCodeBlock({super.key, required this.text, this.color});
  @override
  State<MessageCodeBlock> createState() => _MessageCodeBlockState();
}

class _MessageCodeBlockState extends State<MessageCodeBlock> {
  final horizontal = ScrollController(), vertical = ScrollController();
  bool hovered = false, focused = false, copied = false;
  Timer? reset;
  @override
  void dispose() {
    reset?.cancel();
    horizontal.dispose();
    vertical.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final touch =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final visible = touch || hovered || focused;
    final text = widget.text.endsWith('\n')
        ? widget.text.substring(0, widget.text.length - 1)
        : widget.text;
    return MouseRegion(
      onEnter: (_) => setState(() => hovered = true),
      onExit: (_) => setState(() => hovered = false),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (value) => setState(() => focused = value),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // A separate gutter keeps the copy action off every line of text.
            SizedBox(
              height: touch ? 48 : 32,
              child: Align(
                alignment: Alignment.centerRight,
                child: IgnorePointer(
                  ignoring: !visible,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: Motion.still(context)
                        ? Duration.zero
                        : Motion.tint,
                    child: IconButton(
                      key: const ValueKey('code-copy'),
                      tooltip: MaterialLocalizations.of(context)
                          .copyButtonLabel,
                      iconSize: 16,
                      constraints: BoxConstraints.tightFor(
                        width: touch ? 48 : 32,
                        height: touch ? 48 : 32,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: widget.text),
                        );
                        if (!mounted) return;
                        setState(() => copied = true);
                        reset?.cancel();
                        reset = Timer(const Duration(seconds: 2), () {
                          if (mounted) setState(() => copied = false);
                        });
                      },
                      icon: Icon(
                        copied ? Symbols.check : Symbols.content_copy,
                        color: widget.color ?? context.tone.ink2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (MediaQuery.sizeOf(context).height * .5).clamp(
                  120,
                  420,
                ),
              ),
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context)
                    .copyWith(scrollbars: false),
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  removeBottom: true,
                  removeLeft: true,
                  removeRight: true,
                  child: Scrollbar(
                    controller: horizontal,
                    thumbVisibility: true,
                    interactive: true,
                    notificationPredicate: (n) =>
                        n.metrics.axis == Axis.horizontal,
                    child: Scrollbar(
                      controller: vertical,
                      thumbVisibility: true,
                      interactive: true,
                      notificationPredicate: (n) =>
                          n.metrics.axis == Axis.vertical,
                      child: SingleChildScrollView(
                        controller: vertical,
                        primary: false,
                        child: SingleChildScrollView(
                          controller: horizontal,
                          primary: false,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(12, 0, 16, 16),
                          child: Text(
                            text,
                            textDirection: TextDirection.ltr,
                            softWrap: false,
                            style: markdownStyle(context, color: widget.color)
                                .code!
                                .copyWith(
                                  backgroundColor: Colors.transparent,
                                  height: 1.5,
                                ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
