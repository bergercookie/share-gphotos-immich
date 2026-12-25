import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/theme.dart';
import '../../ui/page.dart';
import 'pair_form.dart';

class NewPairScreen extends StatelessWidget {
  const NewPairScreen({super.key});

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'Pair two albums',
    intro: 'What you share to the pair goes to both. Photos that reach the Immich album another way follow when you open this app.',
    maxWidth: Shape.reading,
    back: () => context.go('/pairs'),
    children: [PairForm(onDone: (pair) => context.go('/pairs/${pair.id}'))],
  );
}
