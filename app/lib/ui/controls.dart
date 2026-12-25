import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import 'crease.dart';
import 'icons.dart';

/// Makes anything pressable, with keyboard focus, a focus ring and semantics.
class Tappable extends StatefulWidget {
  const Tappable({
    super.key,
    required this.builder,
    required this.onTap,
    this.label,
    this.selected,
    this.checked,
    this.button = true,
    this.ringColor,
  });

  final Widget Function(BuildContext context, bool hovered, bool pressed) builder;
  final VoidCallback? onTap;
  final String? label;
  final bool? selected, checked;
  final bool button;
  final Color? ringColor;

  @override
  State<Tappable> createState() => _TappableState();
}

class _TappableState extends State<Tappable> {
  bool _hover = false, _down = false, _focus = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    return Semantics(
      container: true,
      button: widget.button,
      enabled: on,
      selected: widget.selected,
      checked: widget.checked,
      label: widget.label,
      excludeSemantics: widget.label != null,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        enabled: on,
        mouseCursor: on ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onTap?.call())},
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: widget.onTap,
          onTapDown: on ? (_) => setState(() => _down = true) : null,
          onTapUp: on ? (_) => setState(() => _down = false) : null,
          onTapCancel: on ? () => setState(() => _down = false) : null,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: _focus
                  ? Border.all(
                      color: widget.ringColor ?? context.palette.ink,
                      width: 2.5,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    )
                  : null,
            ),
            child: widget.builder(context, _hover && on, _down && on),
          ),
        ),
      ),
    );
  }
}

/// The main action of a screen: two tones meeting at a crease that deepens
/// when pressed.
class FoldButton extends StatelessWidget {
  const FoldButton(this.text, {super.key, required this.onTap, this.busy = false, this.expand = false});

  final String text;
  final VoidCallback? onTap;
  final bool busy, expand;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final on = onTap != null || busy;
    return Tappable(
      label: busy ? '$text, working' : text,
      onTap: busy ? null : onTap,
      builder: (context, hovered, pressed) => TweenAnimationBuilder(
        tween: Tween(end: pressed ? Shape.creasePressed : Shape.creaseSmall),
        duration: Motion.quick(context),
        curve: Motion.curve,
        builder: (context, depth, child) => CustomPaint(
          painter: CreasePainter(
            left: on ? (hovered ? p.blueLit : p.blue) : p.rule,
            right: on ? Color.lerp(hovered ? p.blueLit : p.blue, p.sheet, 0.13)! : Color.lerp(p.rule, p.sheet, 0.2)!,
            depth: depth,
          ),
          child: child,
        ),
        child: Container(
          constraints: const BoxConstraints(minHeight: Shape.control),
          padding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: Space.m),
          width: expand ? double.infinity : null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy) ...[Working(color: p.onBlue), const SizedBox(width: Space.m)],
              Flexible(
                child: Text(
                  text,
                  textAlign: TextAlign.center,
                  style: context.type.strong.copyWith(color: on ? p.onBlue : p.inkSoft),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Any other action.
class PlainButton extends StatelessWidget {
  const PlainButton(this.text, {super.key, required this.onTap, this.glyph, this.danger = false, this.busy = false});

  final String text;
  final VoidCallback? onTap;
  final Glyph? glyph;
  final bool danger, busy;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = onTap == null && !busy ? p.inkSoft : (danger ? p.wax : p.ink);
    return Tappable(
      label: text,
      onTap: busy ? null : onTap,
      builder: (context, hovered, pressed) => AnimatedContainer(
        duration: Motion.quick(context),
        constraints: const BoxConstraints(minHeight: 46),
        padding: const EdgeInsets.symmetric(horizontal: Space.l, vertical: 10),
        decoration: BoxDecoration(
          color: pressed ? p.rule : (hovered ? p.board : p.sheet),
          border: Border.all(color: color, width: Shape.stroke),
          borderRadius: Shape.corner,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (busy) ...[Working(color: color, size: 18), const SizedBox(width: Space.s + 2)],
            if (glyph != null && !busy) ...[
              GlyphIcon(glyph!, size: 18, color: color),
              const SizedBox(width: Space.s + 2),
            ],
            Flexible(
              child: Text(
                text,
                textWidthBasis: TextWidthBasis.longestLine,
                style: context.type.strong.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Text with a line below it that stays clear of the letters.
class Underlined extends StatelessWidget {
  const Underlined(this.text, {super.key, required this.color, this.line});

  final String text;
  final Color color;
  final Color? line;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(color: line ?? color, width: Shape.stroke),
      ),
    ),
    child: Text(
      text,
      textWidthBasis: TextWidthBasis.longestLine,
      style: context.type.strong.copyWith(color: color),
    ),
  );
}

/// An action inside running text or a tight row.
class TextLink extends StatelessWidget {
  const TextLink(this.text, {super.key, required this.onTap, this.glyph});

  final String text;
  final VoidCallback? onTap;
  final Glyph? glyph;

  @override
  Widget build(BuildContext context) {
    final color = context.palette.blue;
    return Tappable(
      label: text,
      onTap: onTap,
      builder: (context, hovered, _) => Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.m),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Underlined(
                text,
                color: color,
                line: color.withValues(alpha: hovered ? 1 : 0.4),
              ),
            ),
            if (glyph != null) ...[const SizedBox(width: Space.xs + 2), GlyphIcon(glyph!, size: 16, color: color)],
          ],
        ),
      ),
    );
  }
}

class IconAction extends StatelessWidget {
  const IconAction(this.glyph, {super.key, required this.label, required this.onTap});

  final Glyph glyph;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    excludeFromSemantics: true,
    child: Tappable(
      label: label,
      onTap: onTap,
      builder: (context, hovered, _) => SizedBox.square(
        dimension: 44,
        child: Center(child: GlyphIcon(glyph, color: hovered ? context.palette.ink : context.palette.inkSoft)),
      ),
    ),
  );
}

/// On or off, drawn as a card that folds shut.
class FoldSwitch extends StatelessWidget {
  const FoldSwitch({super.key, required this.value, required this.onChanged, required this.label, this.detail});

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String label;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return MergeSemantics(
      child: Semantics(
        toggled: value,
        child: Tappable(
          button: false,
          onTap: onChanged == null ? null : () => onChanged!(!value),
          builder: (context, _, _) => Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.s),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: context.type.strong),
                      if (detail != null) Text(detail!, style: context.type.small),
                    ],
                  ),
                ),
                const SizedBox(width: Space.l),
                AnimatedContainer(
                  duration: Motion.quick(context),
                  width: 52,
                  height: 28,
                  padding: const EdgeInsets.all(3),
                  alignment: value ? Alignment.centerRight : Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: value ? p.blue : p.sheet,
                    border: Border.all(color: value ? p.blue : p.inkSoft, width: Shape.stroke),
                    borderRadius: Shape.corner,
                  ),
                  child: AspectRatio(aspectRatio: 1, child: ColoredBox(color: value ? p.onBlue : p.inkSoft)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One of a few choices, as a full-width row.
class ChoiceRow extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.detail,
    this.leading,
    this.multiple = false,
    this.trailing,
  });

  final String title;
  final String? detail;
  final bool selected, multiple;
  final VoidCallback? onTap;
  final Widget? leading, trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Tappable(
      button: false,
      checked: multiple ? selected : null,
      selected: multiple ? null : selected,
      onTap: onTap,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: Motion.quick(context),
        padding: const EdgeInsets.symmetric(horizontal: Space.l, vertical: Space.m),
        constraints: const BoxConstraints(minHeight: Shape.control),
        decoration: BoxDecoration(color: p.sheet, borderRadius: Shape.corner),
        foregroundDecoration: BoxDecoration(
          borderRadius: Shape.corner,
          border: Border.all(
            color: selected ? p.blue : (hovered ? p.inkSoft : p.rule),
            width: selected ? 2.5 : Shape.stroke,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: selected ? p.blue : p.sheet,
                shape: multiple ? BoxShape.rectangle : BoxShape.circle,
                border: Border.all(color: selected ? p.blue : p.inkSoft, width: Shape.stroke),
              ),
              child: selected ? Center(child: GlyphIcon(Glyph.check, size: 14, color: p.onBlue)) : null,
            ),
            const SizedBox(width: Space.m),
            if (leading != null) ...[leading!, const SizedBox(width: Space.m)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: context.type.strong),
                  if (detail != null) Text(detail!, style: context.type.small),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// A text field with its label above it.
class Field extends StatefulWidget {
  const Field({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.help,
    this.error,
    this.secret = false,
    this.keyboard,
    this.autofill,
    this.onSubmitted,
    this.action,
    this.autofocus = false,
    this.enabled = true,
    this.onChanged,
  });

  final String label;
  final TextEditingController controller;
  final String? hint, help, error;
  final bool secret, autofocus, enabled;
  final TextInputType? keyboard;
  final List<String>? autofill;
  final ValueChanged<String>? onSubmitted, onChanged;
  final TextInputAction? action;

  @override
  State<Field> createState() => _FieldState();
}

class _FieldState extends State<Field> {
  late bool _hidden = widget.secret;

  @override
  Widget build(BuildContext context) {
    final type = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(child: Text(widget.label, style: type.smallStrong)),
        const SizedBox(height: Space.xs + 2),
        Semantics(
          label: widget.label,
          child: TextField(
            controller: widget.controller,
            style: type.body,
            obscureText: _hidden,
            enabled: widget.enabled,
            autofocus: widget.autofocus,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: widget.keyboard,
            autofillHints: widget.autofill,
            textInputAction: widget.action,
            onSubmitted: widget.onSubmitted,
            onChanged: widget.onChanged,
            decoration: InputDecoration(
              hintText: widget.hint,
              errorText: widget.error,
              suffixIcon: widget.secret
                  ? IconAction(
                      _hidden ? Glyph.eye : Glyph.eyeOff,
                      label: _hidden ? 'Show' : 'Hide',
                      onTap: () => setState(() => _hidden = !_hidden),
                    )
                  : null,
            ),
          ),
        ),
        if (widget.help != null) ...[const SizedBox(height: Space.xs + 2), Text(widget.help!, style: type.small)],
      ],
    );
  }
}

/// A value to copy elsewhere.
class CopyBox extends StatefulWidget {
  const CopyBox(this.value, {super.key});

  final String value;

  @override
  State<CopyBox> createState() => _CopyBoxState();
}

class _CopyBoxState extends State<CopyBox> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.only(left: Space.l),
      decoration: BoxDecoration(
        color: p.board,
        borderRadius: Shape.corner,
        border: Border.all(color: p.rule, width: Shape.stroke),
      ),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.m),
              child: SelectableText(
                widget.value,
                style: context.type.body.copyWith(fontSize: context.type.small.fontSize),
              ),
            ),
          ),
          IconAction(
            _copied ? Glyph.check : Glyph.copy,
            label: _copied ? 'Copied' : 'Copy',
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: widget.value));
              if (mounted) setState(() => _copied = true);
            },
          ),
        ],
      ),
    );
  }
}

/// Work in progress: a small card folding and unfolding.
class Working extends StatefulWidget {
  const Working({super.key, this.color, this.size = 22});

  final Color? color;
  final double size;

  @override
  State<Working> createState() => _WorkingState();
}

class _WorkingState extends State<Working> with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _turn.value = 0.5;
    } else if (!_turn.isAnimating) {
      _turn.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.color ?? context.palette.blue;
    return Semantics(
      label: 'Working',
      child: AnimatedBuilder(
        animation: _turn,
        builder: (context, _) => CustomPaint(
          size: Size(widget.size * 1.2, widget.size * 0.8),
          painter: CreasePainter(
            left: c,
            right: c.withValues(alpha: 0.35),
            depth: widget.size * 0.45 * Curves.easeInOut.transform(_turn.value),
          ),
        ),
      ),
    );
  }
}
