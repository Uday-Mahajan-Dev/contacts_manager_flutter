import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:flutter/material.dart';

/// Circular contact avatar displaying a validated HTTPS image when reachable,
/// falling back seamlessly to deterministic, high-contrast initials offline or
/// on load error.
class ContactAvatar extends StatelessWidget {
  const ContactAvatar({required this.contact, this.size = 44, super.key});

  final Contact contact;
  final double size;

  static const List<_AvatarColorPair> _palette = [
    _AvatarColorPair(
      background: Color(0xFFDBEAFE),
      foreground: Color(0xFF1E40AF),
    ),
    _AvatarColorPair(
      background: Color(0xFFCCFBF1),
      foreground: Color(0xFF0F766E),
    ),
    _AvatarColorPair(
      background: Color(0xFFE0E7FF),
      foreground: Color(0xFF3730A3),
    ),
    _AvatarColorPair(
      background: Color(0xFFE2E8F0),
      foreground: Color(0xFF1E293B),
    ),
    _AvatarColorPair(
      background: Color(0xFFFEF3C7),
      foreground: Color(0xFF92400E),
    ),
  ];

  /// Computes a stable palette index from [localId] using FNV-1a 32-bit hashing
  /// so the same contact keeps the same color across rebuilds and restarts.
  static int paletteIndexFor(String localId) {
    var hash = 0x811c9dc5;
    for (final unit in localId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash % _palette.length;
  }

  @override
  Widget build(BuildContext context) {
    final pair = _palette[paletteIndexFor(contact.localId)];
    final initialsBadge = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: pair.background, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text(
        contact.initials,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          color: pair.foreground,
          fontWeight: FontWeight.w600,
        ),
        maxLines: 1,
        overflow: TextOverflow.clip,
      ),
    );

    final url = contact.imageUrl?.trim();
    if (url == null || url.isEmpty) {
      return initialsBadge;
    }

    return SizedBox(
      width: size,
      height: size,
      child: ClipOval(
        child: Image.network(
          url,
          width: size,
          height: size,
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          loadingBuilder: (context, child, loadingProgress) {
            if (loadingProgress == null) {
              return child;
            }
            return initialsBadge;
          },
          errorBuilder: (context, error, stackTrace) => initialsBadge,
        ),
      ),
    );
  }
}

class _AvatarColorPair {
  const _AvatarColorPair({required this.background, required this.foreground});

  final Color background;
  final Color foreground;
}
