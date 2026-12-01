import 'package:flutter/material.dart';

class HydraBrand extends StatelessWidget {
  const HydraBrand({super.key, this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Image.asset(
            'assets/brand/black_hydra_logo.png',
            width: compact ? 76 : 104,
            height: compact ? 48 : 68,
            fit: BoxFit.contain,
          ),
        ),
        const SizedBox(width: 12),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('BLACK HYDRA',
                style: TextStyle(
                  fontSize: compact ? 17 : 22,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.3,
                )),
            const SizedBox(height: 2),
            Text('PRIVATE REMOTE ACCESS',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: .56),
                  fontSize: 9,
                  letterSpacing: 2,
                )),
          ],
        ),
      ],
    );
  }
}
