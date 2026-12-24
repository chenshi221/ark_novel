part of '../reader_page.dart';

extension _MacSelection on _ReaderPageState {
  /// SelectionListener 给出的是正文中的实际位置。仅去掉选区两端的空白，保留原文换行和缩进。
  (int, int)? _excerptRange(String body, String selected) {
    final range = _nav.selectionRange;
    if (range == null || range.$1 < 0 || range.$2 > body.length) return null;
    final slice = body.substring(range.$1, range.$2);
    final quote = slice.trim();
    if (quote.isEmpty || quote.replaceAll(_ReaderPageState._wsRe, '') != selected.replaceAll(_ReaderPageState._wsRe, '')) return null;
    final start = range.$1 + slice.length - slice.trimLeft().length;
    return (start, start + quote.length);
  }

  /// 只编辑本书的同词规则，不改全局规则或其他书。关闭带有备注/人物关联的高亮时保留关联。
  Future<void> _applyMark(ReplaceRule rule, Color? color, {String? note, required String inkWord}) async {
    if (color == null && rule.kind == RuleKind.color) {
      await ReplaceRules.clearBookColor(rule, inkWord);
      return;
    }
    final rules = ReplaceRules.all();
    final index = rules.indexWhere((r) => r.id == rule.id);
    if (color == null) {
      if (index == -1) return;
      if (rule.kind == RuleKind.highlight && (RuleNotes.get(widget.aid, rule.id).isNotEmpty || BookCharacters.byRuleId(widget.aid, rule.id) != null)) {
        rules[index] = rules[index].copyWith(enabled: false);
        await ReplaceRules.save(rules);
      } else {
        await ReplaceRules.remove(rule);
      }
      return;
    }
    final updated = (index < 0 ? rule : rules[index]).copyWith(enabled: true, color: color.toARGB32());
    if (index < 0) {
      // 本书手动设置的字色要能覆盖已有的全局同词规则。
      rules.insert(0, updated);
    } else {
      rules[index] = updated;
    }
    if (index < 0 || !rule.enabled || updated.color != rule.color) await ReplaceRules.save(rules);
    if (note != null && note != RuleNotes.get(rule.aid, rule.id)) {
      await RuleNotes.set(rule.aid, rule.id, note);
      _refreshAnnotations();
    }
  }

  Future<void> _toggleGlobalColor(ReplaceRule rule, ReaderPalette palette) async {
    final action = rule.enabled ? '停用' : '启用';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => Theme(
        data: readerThemeData(Theme.of(context), palette, null),
        child: AlertDialog(
          constraints: const BoxConstraints(maxWidth: 370),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
          contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          title: Text('$action全局变色？', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: palette.fg)),
          content: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('此操作影响所有书籍中匹配这条规则的文字。'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(color: palette.bg, borderRadius: BorderRadius.circular(8)),
                child: Row(children: [
                  Icon(Icons.circle, size: 12, color: Color(rule.color)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(rule.pattern, style: TextStyle(color: palette.fg, fontWeight: FontWeight.w600))),
                ]),
              ),
              const SizedBox(height: 10),
              Text('各书单独设置的字色、取消记录和高亮都会保留。', style: TextStyle(fontSize: 13, color: palette.fg.withValues(alpha: 0.75))),
            ],
          )),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    // 确认期间可能发生同步。只更新确认过的那条规则，绝不覆盖新的匹配范围。
    final rules = ReplaceRules.all();
    final i = rules.indexWhere((r) => r.id == rule.id && r.kind == RuleKind.color && r.aid.isEmpty && r.pattern == rule.pattern);
    if (i < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('规则已变更，请重新选择文字')));
    } else if (rules[i].enabled == rule.enabled) {
      await ReplaceRules.save(rules..[i] = rules[i].copyWith(enabled: !rule.enabled));
    }
  }

  Widget _macSelectionMenu(SelectableRegionState region, ReaderPalette palette, TextStyle style) {
    final raw = _selected ?? '';
    final chapter = ref.read(chapterProvider((widget.aid, _cid))).value;
    final body = chapter?.text ?? '';
    final range = _excerptRange(body, raw);
    final selected = range == null ? raw.trim() : body.substring(range.$1, range.$2);
    final excerpt = range == null ? null : placeHighlights(body, HighlightStore.forChapter(widget.aid, _cid))
        .where((h) => h.start == range.$1 && h.end == range.$2).firstOrNull;
    final pattern = _ReaderPageState._patternOf(selected);
    final rules = ReplaceRules.allView();
    Mark? covering(List<Mark>? marks) {
      if (range != null && marks != null) {
        for (final mark in marks) {
          if (mark.start > range.$1) break;
          if (mark.end >= range.$2) return mark;
        }
      }
      return null;
    }

    // Mac 直接右键可能只选到人名中的一个汉字。仅字色操作针对整个命中的词，复制、摘录等仍用实际选区。
    final inkMark = covering(chapter?.ink);
    final hant = ref.read(readerPrefsProvider).hant ? Hant.loaded : null;
    final global = inkMark != null && inkMark.rule.aid.isEmpty
        ? inkMark
        : range == null ? null : ReplaceRules.globalColorAt(body, range.$1, range.$2, hant == null ? rules : ReplaceRules.traditionalView(hant));
    final original = global == null ? null : rules.where((r) => r.id == global.rule.id && r.kind == RuleKind.color && r.aid.isEmpty).firstOrNull;
    // 本书已取消后仍沿用原来的人名，避免再次点颜色时只把中间一个字染色。
    final target = inkMark ?? (global?.rule.enabled == true ? global : null);
    final inkWord = target == null ? selected : body.substring(target.start, target.end);
    final inkPattern = ReplaceRule.selectionPattern(inkWord);
    ReplaceRule? local(RuleKind kind, String target) {
      final matches = rules.where((r) => r.aid == widget.aid && r.kind == kind && r.pattern == target);
      return matches.where((r) => r.enabled).firstOrNull ?? matches.firstOrNull;
    }
    final ink = local(RuleKind.color, inkPattern);
    final highlight = local(RuleKind.highlight, pattern);
    final visibleInk = inkMark?.rule ?? (ink?.enabled == true ? ink : null);
    final visibleHighlight = covering(chapter?.marks)?.rule ?? (highlight?.enabled == true ? highlight : null);
    ReplaceRule ruleFor(RuleKind kind) => (kind == RuleKind.color ? ink : highlight) ?? ReplaceRule(
      pattern: kind == RuleKind.color ? inkPattern : pattern, replacement: '', kind: kind, aid: widget.aid,
      id: '${kind == RuleKind.color ? 'c' : 'h'}${DateTime.now().microsecondsSinceEpoch}',
      color: kind == RuleKind.color ? (visibleInk?.color ?? ruleColors[5]) : ruleColors[2],
      name: kind == RuleKind.highlight && selected.length <= 8 ? selected : '',
    );

    void close() {
      region.hideToolbar();
      region.clearSelection();
    }

    final theme = readerThemeData(Theme.of(context), palette, null);
    final anchor = region.contextMenuAnchors.primaryAnchor;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: CustomSingleChildLayout(
        delegate: _SelectionPosition(anchor - const Offset(8, 8), (style.fontSize ?? 17) * 0.85),
        child: Theme(
          data: theme,
          child: _MacSelectionPanel(
            palette: palette, style: style, selected: selected, inkWord: inkWord,
            ink: visibleInk, highlight: visibleHighlight,
            global: original,
            globalWord: global == null ? '' : body.substring(global.start, global.end),
            onGlobal: () {
              close();
              if (original != null) _toggleGlobalColor(original, palette);
            },
            canClearHighlight: highlight?.enabled == true,
            noted: visibleHighlight != null && RuleNotes.get(widget.aid, visibleHighlight.id).isNotEmpty,
            onPick: (kind, color) {
              close();
              if (pattern.isNotEmpty) _applyMark(ruleFor(kind), color, inkWord: inkWord);
            },
            onCustom: (kind) {
              close();
              if (pattern.isEmpty) return;
              final other = kind == RuleKind.color ? visibleHighlight : visibleInk;
              _customMark(ruleFor(kind), kind == RuleKind.color ? inkWord : selected, palette, style, other == null ? null : Color(other.color),
                  canClear: kind == RuleKind.color ? visibleInk != null : highlight?.enabled == true);
            },
            onCopy: () {
              Clipboard.setData(ClipboardData(text: raw));
              close();
            },
            hasExcerpt: excerpt != null,
            onExcerpt: range == null ? null : () {
              close();
              if (excerpt == null) {
                _saveExcerpt(body, range, quick: true);
              } else {
                _editHighlight(excerpt);
              }
            },
            onBookmark: () {
              close();
              _addBookmark(selection: raw);
            },
            onReplace: () => _replaceFromSelection(region),
          ),
        ),
      ),
    );
  }

  Future<void> _customMark(ReplaceRule rule, String sample, ReaderPalette palette, TextStyle style, Color? other, {bool canClear = true}) async {
    final isInk = rule.kind == RuleKind.color;
    var color = Color(rule.color);
    var note = isInk ? '' : RuleNotes.get(widget.aid, rule.id);
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => Theme(
        data: readerThemeData(Theme.of(context), palette, null),
        child: StatefulBuilder(builder: (context, update) => AlertDialog(
          constraints: const BoxConstraints(maxWidth: 324),
          insetPadding: const EdgeInsets.all(12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          titleTextStyle: Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: 17, fontWeight: FontWeight.w600, color: palette.fg),
          contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          title: Text(isInk ? '自定义字色' : '高亮与备注'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ColorPickerField(
                  color: color.toARGB32(),
                  onChanged: (value) => update(() => color = Color(value)),
                  preview: _MarkPreview(
                    sample: sample, palette: palette, style: style,
                    ink: isInk ? color : other, highlight: isInk ? other : color, noted: note.trim().isNotEmpty,
                  ),
                ),
                if (!isInk) ...[
                  const SizedBox(height: 6),
                  TextFormField(
                    initialValue: note, minLines: 2, maxLines: 4,
                    style: TextStyle(fontSize: 14, color: palette.fg),
                    decoration: InputDecoration(hintText: hz(context, '给本书中的这个词写备注'), isDense: true, filled: true, fillColor: palette.bg),
                    onChanged: (value) => update(() => note = value),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (canClear) TextButton(onPressed: () => Navigator.pop(context, false), child: Text(isInk ? '取消变色' : '取消高亮')),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('保存')),
          ],
        )),
      ),
    );
    if (mounted && saved != null) await _applyMark(rule, saved ? color : null, note: isInk ? null : note.trim(), inkWord: sample);
  }
}

/// 靠近右键位置显示，靠下时优先向上展开；窗口比菜单矮时允许在菜单内部滚动。
class _SelectionPosition extends SingleChildLayoutDelegate {
  const _SelectionPosition(this.anchor, this.gap);
  final Offset anchor;
  final double gap;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final below = anchor.dy + gap;
    final maxY = size.height - childSize.height;
    final y = below <= maxY || anchor.dy < size.height / 2 ? below : anchor.dy - gap - childSize.height;
    return Offset(anchor.dx.clamp(0, size.width - childSize.width), y.clamp(0, maxY));
  }

  @override
  bool shouldRelayout(_SelectionPosition oldDelegate) => anchor != oldDelegate.anchor || gap != oldDelegate.gap;
}

class _MarkPreview extends StatelessWidget {
  const _MarkPreview({required this.sample, required this.palette, required this.style, this.ink, this.highlight, this.noted = false});
  final String sample;
  final ReaderPalette palette;
  final TextStyle style;
  final Color? ink;
  final Color? highlight;
  final bool noted;

  @override
  Widget build(BuildContext context) {
    final mark = readerMarkStyle(darkSurface: palette.fg.computeLuminance() > 0.45, ink: ink, highlight: highlight, noted: noted);
    return Container(
      height: 38,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(color: palette.bg, borderRadius: BorderRadius.circular(8)),
      child: Text(sample.replaceAll(RegExp(r'\s+'), ' '), maxLines: 1, overflow: TextOverflow.ellipsis,
        style: style.copyWith(fontSize: 16, height: 1.35).merge(mark)),
    );
  }
}

class _MacSelectionPanel extends StatefulWidget {
  const _MacSelectionPanel({
    required this.palette, required this.style, required this.selected, this.ink, this.highlight, required this.noted,
    required this.global, required this.globalWord, required this.onGlobal,
    required this.inkWord, required this.canClearHighlight,
    required this.onPick, required this.onCustom, required this.onCopy, required this.hasExcerpt,
    required this.onExcerpt, required this.onBookmark, required this.onReplace,
  });

  final ReaderPalette palette;
  final TextStyle style;
  final String selected;
  final String inkWord;
  final ReplaceRule? ink, highlight;
  final ReplaceRule? global;
  final String globalWord;
  final VoidCallback onGlobal;
  final bool canClearHighlight;
  final bool noted;
  final void Function(RuleKind, Color?) onPick;
  final ValueChanged<RuleKind> onCustom;
  final bool hasExcerpt;
  final VoidCallback? onExcerpt;
  final VoidCallback onCopy, onBookmark, onReplace;

  @override
  State<_MacSelectionPanel> createState() => _MacSelectionPanelState();
}

class _MacSelectionPanelState extends State<_MacSelectionPanel> {
  static const _colors = [
    ('朱红', 0xFFBB4035, 0xFFEE6A54), ('琥珀', 0xFF98570C, 0xFFF9A825), ('松绿', 0xFF187462, 0xFF28A484),
    ('海蓝', 0xFF2968AE, 0xFF388CE1), ('藤紫', 0xFF744BAA, 0xFF9664DF), ('玫红', 0xFFB13A69, 0xFFE35B91),
  ];
  (RuleKind, Color?)? _hover;
  Color get _fg => widget.palette.fg;
  Color? _preview(RuleKind kind, ReplaceRule? current) => _hover?.$1 == kind ? _hover!.$2 : current == null ? null : Color(current.color);

  Widget _row(RuleKind kind) {
    final isInk = kind == RuleKind.color;
    final current = isInk ? widget.ink : widget.highlight;
    final canClear = isInk ? widget.ink != null : widget.canClearHighlight;
    final label = isInk ? '变色' : '高亮';
    final id = isInk ? 'reader_color' : 'reader_highlight';
    final custom = isInk ? '自定义字色' : '高亮与备注';
    final dark = _fg.computeLuminance() > 0.45;
    Widget swatch(int i, Color? color, String name) {
      final active = color != null && current?.color == color.toARGB32();
      final enabled = color != null || canClear;
      final caption = hz(context, name);
      return Expanded(
        child: Semantics(
          button: true,
          enabled: enabled,
          selected: color == null ? null : active,
          label: caption,
          child: Tooltip(
            message: caption,
            excludeFromSemantics: true,
            child: InkWell(
              key: ValueKey('${id}_${i < 0 ? 'clear' : i}'),
              borderRadius: BorderRadius.circular(7),
              onHover: (hovering) => setState(() => _hover = hovering ? (kind, color) : null),
              onTap: enabled ? () => widget.onPick(kind, color) : null,
              child: SizedBox(
                height: 30,
                child: Center(
                  child: color == null
                      ? Icon(Icons.block_rounded, size: 18, color: _fg.withValues(alpha: canClear ? 0.65 : 0.22))
                      : Container(
                          width: 18, height: 18,
                          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(isInk ? 10 : 5)),
                          child: active ? Icon(Icons.check_rounded, size: 14, color: color.computeLuminance() > 0.45 ? Colors.black87 : Colors.white) : null,
                        ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(children: [
      SizedBox(width: 42, child: Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: _fg))),
      for (final (i, c) in _colors.indexed)
        swatch(i, isInk && dark ? readableHighlightColor(Color(c.$2), darkSurface: true) : Color(isInk ? c.$2 : c.$3), '$label · ${c.$1}'),
      swatch(-1, null, isInk ? '仅本书取消变色' : '取消高亮'),
      Expanded(child: IconButton(
        key: ValueKey('${id}_custom'), tooltip: hz(context, custom), onPressed: () => widget.onCustom(kind),
        padding: EdgeInsets.zero, constraints: const BoxConstraints.tightFor(height: 30),
        icon: Icon(isInk ? Icons.palette_outlined : Icons.edit_note_rounded, size: isInk ? 17 : 20, color: _fg.withValues(alpha: 0.75)),
      )),
    ]);
  }

  Widget _action(IconData icon, String label, VoidCallback? action) => Expanded(
    child: TextButton.icon(
      style: TextButton.styleFrom(
        foregroundColor: _fg, alignment: Alignment.centerLeft, minimumSize: const Size(0, 33),
        padding: const EdgeInsets.symmetric(horizontal: 10), tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      ),
      onPressed: action,
      icon: Icon(icon, size: 16),
      label: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ink = _preview(RuleKind.color, widget.ink);
    final highlight = _preview(RuleKind.highlight, widget.highlight);
    return _MacGlass(
      key: const ValueKey('reader_selection_mac'),
      palette: widget.palette,
      radius: 14,
      padding: const EdgeInsets.all(8),
      child: SizedBox(
        width: 278,
        child: SingleChildScrollView(
          primary: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(child: _MarkPreview(
                sample: _hover?.$1 == RuleKind.highlight ? widget.selected : widget.inkWord,
                palette: widget.palette, style: widget.style, ink: ink, highlight: highlight, noted: widget.noted,
              )),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text('本书同词', style: TextStyle(fontSize: 11, color: _fg.withValues(alpha: 0.65)))),
            ]),
            const SizedBox(height: 6),
            _row(RuleKind.color),
            _row(RuleKind.highlight),
            if (widget.global case final rule?) ...[
              Divider(height: 9, indent: 7, endIndent: 7, color: _fg.withValues(alpha: 0.12)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9),
                child: Row(children: [
                  Icon(Icons.public_rounded, size: 16, color: _fg.withValues(alpha: 0.72)),
                  const SizedBox(width: 8),
                  Expanded(child: Text('全局变色 · ${widget.globalWord}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: _fg))),
                  Tooltip(
                    message: hz(context, rule.enabled ? '停用全局变色' : '启用全局变色'),
                    child: Transform.scale(
                      scale: 0.76, alignment: Alignment.centerRight,
                      child: Switch.adaptive(
                        key: const ValueKey('reader_global_color'), value: rule.enabled,
                        activeTrackColor: Theme.of(context).colorScheme.primary,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap, onChanged: (_) => widget.onGlobal(),
                      ),
                    ),
                  ),
                ]),
              ),
            ],
            Divider(height: 13, indent: 7, endIndent: 7, color: _fg.withValues(alpha: 0.12)),
            Row(children: [
              _action(Icons.format_underlined_rounded, widget.hasExcerpt ? '编辑摘录' : '划线摘录', widget.onExcerpt),
              _action(Icons.copy_rounded, '复制', widget.onCopy),
            ]),
            Row(children: [
              _action(Icons.bookmark_add_outlined, '加书签', widget.onBookmark),
              _action(Icons.find_replace_rounded, '替换/屏蔽', widget.onReplace),
            ]),
          ]),
        ),
      ),
    );
  }
}
