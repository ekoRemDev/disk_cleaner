import 'package:material_ui/material_ui.dart';

import 'cleaner.dart';

class SizeChart extends StatelessWidget {
  const SizeChart({super.key, required this.cleaner});

  final Cleaner cleaner;

  @override
  Widget build(BuildContext context) {
    final bars = cleaner.chartBars;
    if (bars.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final largest = bars.first.bytes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Largest folders', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        for (final bar in bars)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                SizedBox(
                  width: 190,
                  child: Text(bar.name, overflow: TextOverflow.ellipsis),
                ),
                Expanded(
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: bar.bytes / largest,
                    child: Container(
                      height: 16,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(4),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 84,
                  child: Text(
                    formatBytes(bar.bytes),
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
