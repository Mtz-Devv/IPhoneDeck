# iPhoneDeck

Convierte tu **iPhone (iOS 17+)** en un dock OLED estilo **Apple StandBy** + **Stream Deck 5×3** conectado de forma inalámbrica y cifrada de extremo a extremo a tu **Mac (macOS 14+)**.

100% **Swift 6 y SwiftUI** en ambos extremos, **cero dependencias de terceros** y listo para firmar con tu **Apple ID personal gratuito** en tu iPhone 15 Pro.

---

## Características principales

- **Dock OLED StandBy + Stream Deck 5×3:**
  - Dashboard OLED negro puro (`#000000`) con reloj con segundos, batería dual (Mac + iPhone), clima + pronóstico por hora, reproductor Spotify/Apple Music, controles de volumen/micrófono CoreAudio, accesos rápidos, telemetría en vivo (CPU, RAM, temperatura SoC Apple Silicon, tráfico de red `↓/↑ KB/s` con sparklines), temporizador Pomodoro y ticker cripto.
  - Stream Deck **5×3** en horizontal (adaptable a `3×5` en vertical) con múltiples páginas, **SF Symbols nativos en iOS** (sin sobrecarga de PNG Base64) e íconos de `.app` de macOS.
  - Espejo de notificaciones del Centro de Notificaciones de macOS con sincronización de descarte y botón **Borrar todo**.
  - **Modo Noche OLED** (carmesí ultra tenue) manual o programado (`22:00 – 07:00`) + **OLED Pixel-Shifting** cada 60 s para evitar quemado de pantalla.
- **Seguridad de extremo a extremo (E2EE) sin compromisos:**
  - Descubrimiento Bonjour local (`_iphonedeck._tcp`, `includePeerToPeer = false`) mediante `Network.framework` (`NWListener` / `NWBrowser`).
  - Handshake criptográfico nativo con `CryptoKit`: **ECDH P-256 efímero**, identidad **ECDSA P-256 persistente en Keychain** (macOS e iOS), **TOFU anti-MITM** y cifrado de todos los frames en **AES-256-GCM** (`HKDF-SHA256`, info `"iPhoneDeck-v1-AES256GCM"`).
  - **PIN de 6 dígitos** con expiración de 5 minutos, comparación en tiempo constante, bloqueo de 60 s tras 5 intentos fallidos + rotación inmediata del PIN, y token persistente (`id_...`) en **Keychain** para reconexión silenciosa.
- **Agente ligero en la barra de menú de macOS (`LSUIElement`):**
  - Control de volumen y silencio de micrófono por **CoreAudio HAL** (cero AppleEvents en el camino rápido).
  - Control de **Spotify** y **Apple Music** con caché de carátulas por `artworkId`.
  - Ejecución de acciones `LAUNCH_APP`, `RUN_SCRIPT` (Kitty con fallback a `Terminal.app`) y `MEDIA_COMMAND`.
  - **Editor visual de Deck** con arrastrar y soltar (`5×3`), perfiles JSON importables/exportables y sincronización cifrada en tiempo real.

---

## Estructura del repositorio

```text
iPhoneDeck/
├── macos-agent/                 # Agente de barra de menú (Swift 6, SwiftUI, AppKit, CoreAudio, SPM)
├── ios-client/                  # App iPhone (Swift 6, SwiftUI, iOS 17+, proyecto Xcode)
├── shared-protocol/PROTOCOL.md  # Especificación del protocolo WebSocket E2EE v1.0
├── .github/workflows/ci.yml     # CI automático para macOS (swift test + .app) e iOS (xcodebuild)
├── LICENSE                      # Licencia MIT
├── .gitignore
└── README.md
```

---

## 1. Compilar y ejecutar el agente en macOS

### Opción A — Ejecutar rápido con Swift Package Manager (SPM)

```bash
cd macos-agent
swift test
swift run iPhoneDeckAgent
```

### Opción B — Generar el bundle `iPhoneDeckAgent.app` (recomendado)

El script `build-app.sh` compila en modo `release`, genera el ícono nativo `AppIcon.icns`, empaqueta `iPhoneDeckAgent.app` y lo firma localmente (puedes definir `IPHONEDECK_CODESIGN_IDENTITY` si tienes certificado propio para que macOS conserve los permisos de Accesibilidad entre compilaciones):

```bash
cd macos-agent
./build-app.sh
open iPhoneDeckAgent.app
```

> **Permisos recomendados en macOS:**
> - **Red local:** acéptalo la primera vez para anunciar `_iphonedeck._tcp` por Bonjour.
> - **Accesibilidad** (*Ajustes del Sistema → Privacidad y seguridad → Accesibilidad*): opcional, requerido solo si deseas reflejar y descartar notificaciones de macOS en tu iPhone.
> - **Automatización:** acéptalo cuando controles Spotify, Apple Music o Terminal.

---

## 2. Instalar la app en tu iPhone 15 Pro con Xcode (firma personal gratuita)

No necesitas cuenta de Apple Developer de pago (\$99/año). El proyecto no usa capacidades de pago (ni Push Notifications, ni App Groups, ni iCloud).

1. Abre el proyecto en Xcode:
   ```bash
   open ios-client/iPhoneDeck.xcodeproj
   ```
2. Selecciona el target **`iPhoneDeck`** → pestaña **Signing & Capabilities**.
3. Marca **Automatically manage signing**, elige tu **Team** (tu Apple ID personal gratuito) y cambia el **Bundle Identifier** a uno único, por ejemplo:
   `com.tuusuario.iphonedeck`
4. En tu iPhone 15 Pro, activa el **Modo de desarrollador** (*Ajustes → Privacidad y seguridad → Modo de desarrollador*) y conéctalo por USB-C (o Wi-Fi si ya está emparejado en Xcode).
5. Elige tu **iPhone 15 Pro** como destino en Xcode y pulsa **⌘R (Run)**.
6. Si es la primera vez que firmas con tu Apple ID gratuito, confía en tu certificado en el iPhone:
   *Ajustes → General → VPN y gestión de dispositivos → App de desarrollador → Confiar*.

> **Nota sobre firma personal gratuita:** Apple limita las apps firmadas con cuenta gratuita a **7 días** de vigencia (solo vuelve a pulsar `⌘R` en Xcode para renovar por otros 7 días, conservando tus datos del Keychain).

---

## 3. Vinculación inicial con PIN de 6 dígitos

1. Asegúrate de que tu **Mac** y tu **iPhone 15 Pro** estén en la **misma red Wi-Fi**.
2. Abre **iPhoneDeck Agent** en la Mac y haz clic en su ícono en la barra de menú para ver el **PIN de 6 dígitos** (válido por 5 minutos) y la huella ECDSA.
3. Abre **iPhoneDeck** en tu iPhone y acepta el permiso de **Red local**.
4. Tu Mac aparecerá automáticamente por Bonjour (`_iphonedeck._tcp`). Toca tu Mac (o ingresa su IP y puerto `8766` manualmente).
5. Introduce el **PIN de 6 dígitos**. Una vez vinculado:
   - La huella ECDSA de la Mac queda fijada (**TOFU**) en el Keychain del iPhone.
   - El token persistente (`id_...`) se guarda en Keychain en ambos dispositivos para **reconexiones silenciosas automáticas**.

---

## 4. Ejecutar pruebas unitarias

### Pruebas del agente macOS (Swift Testing)

```bash
cd macos-agent
swift test
```

### Pruebas de protocolo y criptografía del cliente iOS (XCTest)

```bash
cd ios-client
xcodebuild -project iPhoneDeck.xcodeproj \
  -scheme iPhoneDeck \
  -sdk iphonesimulator \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO \
  build-for-testing
```

*(O presiona `⌘U` directamente dentro de Xcode sobre cualquier simulador de iPhone).*

---

## 5. Subir `iPhoneDeck` a GitHub como repositorio nuevo

1. Crea un repositorio vacío llamado **`iPhoneDeck`** en GitHub (sin README ni licencia para evitar conflictos).
2. Ejecuta estos comandos dentro de la carpeta del proyecto nuevo:

```bash
cd /Users/dm/Documents/iPhoneDeck
git init -b main
git add .
git commit -m "feat: initial iPhoneDeck macOS agent and iOS SwiftUI app with E2EE"
git remote add origin https://github.com/TU_USUARIO/iPhoneDeck.git
git push -u origin main
```

---

## Licencia

Distribuido bajo licencia **MIT**. Consulta [LICENSE](LICENSE).
