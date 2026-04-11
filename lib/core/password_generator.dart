import 'dart:math';

class PasswordStrength {
  PasswordStrength({
    required this.length,
    required this.uppercase,
    required this.lowercase,
    required this.digits,
    required this.symbols,
  });

  final int length;
  final bool uppercase;
  final bool lowercase;
  final bool digits;
  final bool symbols;
}

String generatePassword(PasswordStrength s) {
  final upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  final lower = 'abcdefghijkmnopqrstuvwxyz';
  final digit = '23456789';
  final sym = r'!@#$%^&*()-_=+[]{};:,.?';

  final pools = <String>[];
  if (s.uppercase) pools.add(upper);
  if (s.lowercase) pools.add(lower);
  if (s.digits) pools.add(digit);
  if (s.symbols) pools.add(sym);
  if (pools.isEmpty) {
    pools.add(lower);
  }

  final rnd = Random.secure();

  // Ensure at least one from each selected pool.
  final chars = <String>[
    for (final p in pools) p[rnd.nextInt(p.length)],
  ];

  final all = pools.join();
  while (chars.length < s.length) {
    chars.add(all[rnd.nextInt(all.length)]);
  }

  chars.shuffle(rnd);
  return chars.join();
}

