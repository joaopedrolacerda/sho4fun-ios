# Shot4Fun para macOS (Swift)

Versão nativa para Apple Silicon e Intel macOS (macOS 13+) escrita em **Swift** puro com `AppKit`, `CoreGraphics`, `ScreenCaptureKit` e `Carbon`.

## Recursos

- **Menu Bar App (`LSUIElement`)**: roda discretamente na barra superior do macOS (sem ocupar o Dock), com ícone adaptável ao Modo Claro e Escuro.
- **Atalhos globais nativos**: **`⌘⇧S`** e **`⌘⇧2`** (funcionam sem precisar de permissão de Acessibilidade).
- **Captura Retina 1:1**: usa `ScreenCaptureKit` (`SCScreenshotManager`) no macOS 14+ e fallback via `screencapture` no macOS 13.
- **Mesmas ferramentas da versão Windows**:
  - Seleção redimensionável com 8 alças, borda tracejada e badge de dimensões reais em pixels.
  - **Desenho livre (`1`/`P`)**, **Seta (`2`/`A`)**, **Linha (`3`/`L`)**, **Retângulo (`4`/`R`)**, **Marca-texto (`5`/`H`)** e **Mover (`V`)**.
  - **10 cores vibrantes** + **4 espessuras** (e ajuste fino pelo scroll/trackpad).
  - **Desfazer/Refazer** (`⌘Z` / `⌘⇧Z`).
  - **Copiar (`⌘C` ou `Enter`)** em PNG + TIFF direto para o Clipboard e **Salvar PNG (`⌘S`)** com diálogo nativo `NSSavePanel`.

## Como compilar no Mac

Requisito: Xcode ou Xcode Command Line Tools (`xcode-select --install`).

```bash
chmod +x build_app.sh
./build_app.sh
open Shot4Fun.app
```

Na primeira captura, o macOS solicitará permissão de **Gravação de Tela** (*Ajustes do Sistema → Privacidade e Segurança → Gravação de Tela*). Depois de habilitar, reinicie o `Shot4Fun.app`.
