part of '../reader_page.dart';

/// 手机上的阅读器菜单：和 Mac 一样不再用盖住正文的上下实心栏，改成浮在正文上的圆角块。
/// 常用的目录、书签列表、夜间、设置留在底部卡片里，单手够得着；顶部放返回、加书签、搜索和「更多」，
/// 朗读是底部卡片右上方的一个圆形按钮（参考 Reeden 手机版）。
extension _PhoneReaderMenu on _ReaderPageState {
  static const double _button = 44;

  /// 顶部：左边返回和书名、章节名，右边加书签、搜索和更多。
  Widget _phoneTopMenu({
    required ReaderPrefs prefs,
    required ReaderPalette palette,
    required Color accent,
    required NovelPage? novel,
    required AsyncValue<Chapter> content,
    required String title,
    required bool incognito,
  }) {
    final fg = palette.fg;
    final catalogue = novel?.catalogue ?? const <CatVolume>[];
    final book = _bookTitle;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: _MacGlass(
                  key: const ValueKey('reader_mac_title'),
                  palette: palette,
                  radius: 18,
                  padding: const EdgeInsets.only(left: 2, right: 14),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _MacIconButton(icon: Icons.arrow_back_rounded, tooltip: '返回', color: fg, size: _button, onPressed: _leaveReader),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              book ?? title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w600, color: fg),
                            ),
                            if (book != null && title.isNotEmpty)
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, height: 1.3, color: fg.withValues(alpha: 0.6)),
                              ),
                          ],
                        ),
                      ),
                      if (incognito)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Tooltip(
                            message: hz(context, '无痕模式'),
                            child: Icon(Icons.visibility_off_outlined, size: 15, color: fg.withValues(alpha: 0.6)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            _MacGlass(
              palette: palette,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _MacIconButton(
                    key: const ValueKey('reader_phone_bookmark'),
                    icon: Bookmarks.has(widget.aid, _cid, _offset) ? Icons.bookmark : Icons.bookmark_border,
                    tooltip: Bookmarks.has(widget.aid, _cid, _offset) ? '已加书签' : '添加书签',
                    color: fg,
                    size: _button,
                    onPressed: _addBookmark,
                  ),
                  _MacIconButton(
                    key: const ValueKey('reader_phone_search'),
                    icon: Icons.search_rounded,
                    tooltip: '书内搜索',
                    color: fg,
                    size: _button,
                    onPressed: () => _openSearchSheet(catalogue, palette, accent),
                  ),
                  _macMoreMenu(prefs: prefs, palette: palette, accent: accent, catalogue: catalogue, phone: true, novel: novel),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 底部卡片右上方的圆形朗读按钮；正在朗读或自动阅读时换成对应的控制条，这个按钮就不显示。
  Widget _phoneTtsButton(ReaderPalette palette, AsyncValue<Chapter> content) => Align(
    alignment: Alignment.centerRight,
    child: Padding(
      padding: const EdgeInsets.only(right: 4),
      child: _MacGlass(
        palette: palette,
        radius: 24,
        padding: const EdgeInsets.all(2),
        child: _MacIconButton(
          key: const ValueKey('reader_mac_tts'),
          icon: Icons.headphones_outlined,
          tooltip: '朗读',
          color: palette.fg,
          size: _button,
          onPressed: () => content.whenData(_startTts),
        ),
      ),
    ),
  );

  /// 底部卡片最下面一排：目录、书签列表、夜间、设置。
  Widget _phoneActions({
    required ReaderPrefs prefs,
    required ReaderPalette palette,
    required ReaderPalette basePalette,
    required Color accent,
    required NovelPage? novel,
  }) {
    final fg = palette.fg;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: fg.withValues(alpha: 0.08))),
      ),
      child: Row(
        children: [
          for (final (icon, label, onTap) in <(IconData, String, VoidCallback)>[
            (Icons.format_list_bulleted_rounded, '目录', () => _openCatalogueSheet(novel?.catalogue ?? const [], palette, accent)),
            // 打开目录弹窗，直接停在书签页，看这本书的全部书签
            (Icons.bookmarks_outlined, '书签', () => _openCatalogueSheet(novel?.catalogue ?? const [], palette, accent, tab: 1)),
            (
              basePalette.isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              basePalette.isDark ? '日间' : '夜间',
              () => ref.read(readerPrefsProvider.notifier).update(toggleReaderNight(ref.read(readerPrefsProvider), Theme.of(context).colorScheme)),
            ),
            (Icons.text_fields_rounded, '设置', () => _openSettingsSheet(palette, accent)),
          ])
            Expanded(
              child: AppPressScale(
                scale: 0.92,
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIconSwap(
                          child: Icon(icon, key: ValueKey(icon), size: 21, color: fg.withValues(alpha: 0.85)),
                        ),
                        const SizedBox(height: 2),
                        Text(label, maxLines: 1, style: TextStyle(fontSize: 11, color: fg.withValues(alpha: 0.65))),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
