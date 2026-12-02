import 'dart:math';

/// The most a wait may be shortened or stretched: plus or minus 20 %.
const double jitterSpread = 0.2;

/// [base] changed by up to plus or minus [jitterSpread] at random, so many
/// phones that lost the same network do not all come back at the same
/// instant. [random] is injected so tests can pin it.
Duration withJitter(Duration base, Random random) {
  final factor = 1 - jitterSpread + 2 * jitterSpread * random.nextDouble();
  return Duration(milliseconds: (base.inMilliseconds * factor).round());
}
