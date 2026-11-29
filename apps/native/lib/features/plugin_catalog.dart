import 'package:flutter/material.dart';

import '../ui/design.dart';

/// Shared directory layout; each source keeps its own search and lifecycle.
class PluginCatalog extends StatelessWidget {
  final ScrollController scroll;
  final Widget search;
  final String backToTopLabel;
  final List<Widget> actions;
  final Widget? filters, notice, empty, footer;
  final bool loading;
  final int count;
  final Widget Function(int index, bool wide) itemBuilder;
  const PluginCatalog({
    super.key,
    required this.scroll,
    required this.search,
    required this.backToTopLabel,
    required this.count,
    required this.itemBuilder,
    this.actions = const [],
    this.filters,
    this.notice,
    this.empty,
    this.footer,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide =
          !context.tone.glass &&
          constraints.maxWidth >= 560 &&
          MediaQuery.textScalerOf(context).scale(14) <= 20;
      final columns = wide ? 2 : 1;
      final list = CustomScrollView(
        controller: scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: search),
                      ...actions,
                    ],
                  ),
                  if (filters != null) ...[
                    const SizedBox(height: 12),
                    filters!,
                  ],
                  ?notice,
                ],
              ),
            ),
          ),
          if (loading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (count == 0)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Center(child: empty),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.builder(
                itemCount: (count / columns).ceil(),
                itemBuilder: (context, row) {
                  final at = row * columns;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: wide
                        ? IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: itemBuilder(at, true)),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: at + 1 < count
                                      ? itemBuilder(at + 1, true)
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ),
                          )
                        : itemBuilder(at, false),
                  );
                },
              ),
            ),
          if (footer != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(right: 72),
                child: footer!,
              ),
            ),
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 80),
          ),
        ],
      );
      return Stack(
        children: [
          Positioned.fill(child: list),
          Positioned(
            right: 16,
            bottom: MediaQuery.paddingOf(context).bottom + 16,
            child: AnimatedBuilder(
              animation: scroll,
              builder: (context, _) {
                final visible = scroll.hasClients && scroll.offset > 240;
                return IgnorePointer(
                  ignoring: !visible,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: Motion.still(context)
                        ? Duration.zero
                        : Motion.tint,
                    child: ExcludeSemantics(
                      excluding: !visible,
                      child: IconButton.filledTonal(
                        key: const ValueKey('plugin-catalog-top'),
                        tooltip: backToTopLabel,
                        constraints: const BoxConstraints.tightFor(
                          width: 48,
                          height: 48,
                        ),
                        icon: const Icon(Icons.vertical_align_top, size: 20),
                        onPressed: !visible
                            ? null
                            : () {
                                if (Motion.still(context)) {
                                  scroll.jumpTo(0);
                                } else {
                                  scroll.animateTo(
                                    0,
                                    duration: const Duration(milliseconds: 240),
                                    curve: Curves.easeOutCubic,
                                  );
                                }
                              },
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
    },
  );
}

/// Skills, plugins and connectors use the same status/category filter row.
class PluginCatalogFilters extends StatelessWidget {
  final bool selectedOnly;
  final String allLabel, selectedLabel, category;
  final Map<String, String> categories;
  final ValueChanged<bool> onSelectedOnly;
  final ValueChanged<String> onCategory;
  final String keyPrefix;
  const PluginCatalogFilters({
    super.key,
    required this.selectedOnly,
    required this.allLabel,
    required this.selectedLabel,
    required this.category,
    required this.categories,
    required this.onSelectedOnly,
    required this.onCategory,
    required this.keyPrefix,
  });

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 16,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Segment<bool>(
        value: selectedOnly,
        options: {false: Text(allLabel), true: Text(selectedLabel)},
        onChanged: onSelectedOnly,
      ),
      ActionMenu<String>(
        key: ValueKey('$keyPrefix-category-menu'),
        tooltip: allLabel,
        items: [
          for (final entry in {'': allLabel, ...categories}.entries)
            MenuAction(
              key: ValueKey(
                '$keyPrefix-category-${entry.key.isEmpty ? 'all' : entry.key}',
              ),
              value: entry.key,
              label: entry.value,
              selected: category == entry.key,
            ),
        ],
        onSelected: onCategory,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    category.isEmpty ? allLabel : categories[category]!,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Symbols.expand_more, size: 18),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}

class PluginTile extends StatelessWidget {
  final Widget icon;
  final String name, description;
  final Widget? status;
  final VoidCallback onTap;
  final bool wide;
  const PluginTile({
    super.key,
    required this.icon,
    required this.name,
    required this.description,
    required this.onTap,
    required this.wide,
    this.status,
  });

  @override
  Widget build(BuildContext context) {
    final tone = context.tone;
    final text = Theme.of(context).textTheme;
    return Material(
      color: wide ? tone.sidebar : Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(wide ? 16 : 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(width: 32, height: 32, child: Center(child: icon)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(Symbols.chevron_right, size: 18, color: tone.ink3),
                ],
              ),
              if (description.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall?.copyWith(fontSize: 13, height: 1.5),
                ),
              ],
              if (status != null) ...[const SizedBox(height: 12), status!],
            ],
          ),
        ),
      ),
    );
  }
}
