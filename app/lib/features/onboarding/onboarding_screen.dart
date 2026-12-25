import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/icons.dart';
import '../pairs/pair_form.dart';
import 'connect_forms.dart';

/// First run: connect Immich, choose the first pair, and connect Google only
/// if that pair should fill itself.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  late int _step = AppScope.read(context).status.immich.connected ? 1 : 0;

  @override
  Widget build(BuildContext context) {
    final type = context.type;
    final p = context.palette;
    final (title, text, body) = switch (_step) {
      0 => (
        'Connect Immich',
        'Twofold adds photos to your Immich albums and notices when others appear there.',
        ImmichForm(onDone: () => setState(() => _step = 1)) as Widget,
      ),
      _ => (
        'Pair two albums',
        'Choose an Immich album and the Google Photos album that belongs with it. What you share to the pair goes to both.',
        PairForm(onDone: (_) => context.go('/pairs')),
      ),
    };
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: Space.xxl),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Align(alignment: Alignment.centerLeft, child: Wordmark(size: 30)),
                    ),
                    IconAction(Glyph.logout, label: 'Log out', onTap: AppScope.read(context).logout),
                  ],
                ),
                const SizedBox(height: Space.xxl),
                Semantics(
                  label: 'Step ${_step + 1} of 2',
                  child: AnimatedSwitcher(
                    duration: Motion.page(context),
                    child: CustomPaint(
                      key: ValueKey(_step),
                      size: const Size(120, 22),
                      painter: CreasePainter(
                        left: p.blue,
                        right: _step > 0 ? p.blue : p.sheet,
                        depth: 5,
                        outline: p.ink,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: Space.l),
                Semantics(header: true, child: Text(title, style: type.poster)),
                const SizedBox(height: Space.s),
                Text(text, style: type.soft),
                const SizedBox(height: Space.xl),
                body,
                if (_step == 1) TextLink('Do this later', onTap: () => context.go('/pairs')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
