# Echo iOS ↔ Android Parity

## Android 0.4.17 Sync Rules

### 1. Mood Progress Bar (Phase 2 Requirement)
- **Visual style**: Thin, low-saturation soft gradient along the played portion of the progress bar.
- **No floating chorus dots**: Do not render floating chorus/highlight dots on or above the progress bar.
- **Unplayed portion**: Must retain the original/default track color; **only the played portion** uses the mood gradient.
- **Phase 1 status**: `FullPlayerView` uses SwiftUI `Slider` with `.tint(theme.current.accentColor)`, which tints only the played portion and preserves the original unplayed track color. Phase 2 mood progress bar must follow all rules above.

### 2. Advanced Blur & Liquid Glass
- **Default ON** when the device supports it (`iOS 26+` uses native `GlassEffectContainer` / `.glassEffect`; `iOS 17–25` uses `.ultraThinMaterial` blur fallback).
- **User control**: Settings toggle (`高级模糊与液态玻璃`, persisted via `echo.liquidGlass.enabled`) can turn it OFF (falling back to solid `secondarySystemBackground`), and system Reduce Transparency is respected.

### 3. Core Audio Resolution & Engine Parity
- **Race rules (`Resolver.swift`)**:
  - Bilibili uses direct resolution only.
  - Other platforms try direct resolution first, then race cross-platform search + direct + LX scripts (max 4 concurrent script slots, 1 slot reserved for cross-platform while searching, fairness burst cap of 3).
  - GD Music fallback starts after 3s elapsed OR when all primary tasks exhaust; first valid non-preview URL wins even after GD starts; 25s overall timeout.
- **GD strict match (`GdMusic.swift`)**:
  - NFKC + lowercased + punctuation-stripped title match, exact sorted artist set match, version/recording marker subset check (`live`, `cover`, `remix`, `dj`, `伴奏`, `翻唱`, etc.).
- **LX JavaScriptCore host (`LxScriptEngine.swift`)**:
  - Supports `lx.on`, `lx.send`, `lx.request`, `setTimeout`/`setInterval`, `lx.utils.buffer`, `lx.utils.crypto` (`md5`, `sha1`, `sha256`, `sha384`, `sha512`, `aesEncrypt` ECB/CBC).
  - Known gaps vs Android: `rsaEncrypt` and `zlib` (`inflate`/`deflate`) throw unsupported; Netease direct resolution uses public endpoint (no authenticated EAPI v1 session yet).
