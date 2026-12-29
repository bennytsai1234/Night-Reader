import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_library.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 抽查哪些書：自動挑，或自己勾最多 [aiShelfAdsMaxBooks] 本。每勾一次就交給
/// [onChanged]；只決定 AI 看哪幾本，和規則套用到哪些書分開。
class AiShelfAdsBooksPage extends StatefulWidget {
  const AiShelfAdsBooksPage({
    super.key,
    required this.books,
    required this.selected,
    required this.onChanged,
  });

  final List<Book> books;

  /// 勾起來的書的網址；空的是自動挑。
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  @override
  State<AiShelfAdsBooksPage> createState() => _AiShelfAdsBooksPageState();
}

class _AiShelfAdsBooksPageState extends State<AiShelfAdsBooksPage> {
  late final Set<String> _selected = {...widget.selected};

  void _change(VoidCallback change) {
    AppHaptics.select();
    setState(change);
    widget.onChanged({..._selected});
  }

  @override
  Widget build(BuildContext context) {
    final full = _selected.length >= aiShelfAdsMaxBooks;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(title: '抽查的書'),
      body: GroupedListView(
        children: [
          GroupedSection(
            children: [
              GroupedCheckRow(
                title: '自動挑選',
                selected: _selected.isEmpty,
                onTap: () => _change(_selected.clear),
              ),
            ],
          ),
          GroupedSection(
            sliced: true,
            children: [
              GroupedRow(
                title: '自己選',
                heading: true,
                value: '${_selected.length} / $aiShelfAdsMaxBooks 本',
              ),
              for (final book in widget.books)
                GroupedCheckRow(
                  title: context.zh(book.name),
                  subtitle: book.isLocal ? '本地書' : book.originName,
                  translate: false,
                  exclusive: false,
                  selected: _selected.contains(book.bookUrl),
                  enabled: !full || _selected.contains(book.bookUrl),
                  onTap: () => _change(() {
                    if (!_selected.remove(book.bookUrl)) {
                      _selected.add(book.bookUrl);
                    }
                  }),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
