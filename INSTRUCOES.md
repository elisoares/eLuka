# eLuka — instruções

Leitor de texto em voz alta para macOS (SwiftUI). Lê o texto destacando a palavra atual, com vozes neurais da Microsoft (pt-BR, inglês, italiano, alemão) e vozes do sistema como reserva.

## Estrutura da pasta

    eLuka/
      Package.swift, Info.plist, build.sh   projeto e build
      AppIcon_1024.png, AppIcon.icns        ícone (modelo E3)
      Helper/eluka_tts.py                    motor das vozes Microsoft (edge-tts)
      Sources/eLuka/                         código: eLukaApp, ContentView, SpeechManager,
                                            TextViewRepresentable, VoiceCatalog,
                                            ColorPalette, EdgeTTS
      Icones/                               modelos de ícone (A–D, E1–E4)
      build.noindex/eLuka.app                        app compilado

## Compilar e instalar

    cd eLuka
    ./build.sh
    rm -rf /Applications/eLuka.app && cp -R build.noindex/eLuka.app /Applications/eLuka.app
    open /Applications/eLuka.app

Requisitos: macOS 14+, Xcode ou Command Line Tools, internet (instala/atualiza o edge-tts em ~/Library/Application Support/eLuka/venv).

Depois de mudar o Info.plist (serviços) ou o ícone, registre de novo:

    /System/Library/CoreServices/pbs -flush; /System/Library/CoreServices/pbs -update

Se o ícone antigo continuar no Dock: `killall Dock`.

## Uso

- Cole/digite o texto e clique Play. Pause continua de onde parou; Stop encerra.
- Voz: menu agrupado por idioma e gênero. Português só pt-BR. Vozes "Neural Microsoft" precisam de internet.
- Velocidade, volume e tom: mudar durante a leitura continua da palavra atual com o novo valor (volume Microsoft muda ao vivo). O botão "Padrão" restaura velocidade 0.50, volume 100% e tom 1.00..
- Atalhos: ⌘↩ Play/Pause · Esc Stop · ⌘K limpar · ⌘O importar .txt · ⌘E exportar texto.

## Leitura a partir de qualquer app: "Dai Luca, parla!"

Selecione um texto em qualquer app, clique com o botão direito > Serviços > **Dai Luca, parla!** e escolha a voz:

No topo: 1. Português (Antonio) · 2. Inglês (Andrew) · 3. Italiano (Diego) · 4. Alemão (Conrad). Abaixo, as demais vozes por idioma.

O eLuka abre, coloca o texto na janela e lê. A voz escolhida fica como voz atual do app.

Se o item não aparecer: Ajustes do Sistema > Teclado > Atalhos de Teclado > Serviços > Texto > ligue os itens "Dai Luca, parla!". Alguns apps só mostram Serviços depois de reabertos.

## Problemas comuns

- "Vozes Microsoft indisponíveis": rode `./build.sh` com internet.
- Voz Microsoft para de funcionar: o serviço é não oficial; rode `./build.sh` de novo (atualiza o edge-tts).
- App bloqueado pelo macOS: botão direito no app > Abrir (não tem assinatura de desenvolvedor).

## Editar o projeto

É um Swift Package (sem .xcodeproj). Abra no VS Code: `code eLuka.code-workspace` (instale a extensão Swift quando sugerida). Compilar, instalar e abrir o app: ⇧⌘B. Para usar o Xcode (precisa instalar), File > Open > Package.swift.

## Xcode

Abra `eLuka.xcodeproj` (duplo clique). Alvo "eLuka", macOS 14+, assinatura ad-hoc. O motor das vozes Microsoft continua vindo do ./build.sh (venv em ~/Library/Application Support/eLuka). Se criar/renomear arquivos .swift, adicione-os ao alvo no Xcode. Na 1ª vez, aceite a licença: `sudo xcodebuild -license accept`.
