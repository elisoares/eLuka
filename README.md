<p align="center"><img src="docs/eluka-icon.png" alt="Ícone do eLuka" width="128"></p>

# eLuka

Leitor de texto em voz alta para macOS (SwiftUI + AVSpeechSynthesizer). Requer macOS 14+ e Xcode 15+.

<p align="center"><img src="docs/eluka-window.png" alt="Janela do eLuka: voz, velocidade, volume, tom, equalizador e área de texto" width="640"></p>

## O que tem na janela

- **Voz, idioma, velocidade, volume e tom** no topo, com o botão Padrão para voltar aos valores originais.
- **Equalizador** com o cronômetro e as barras de nível, e as predefinições para as vozes Microsoft.
- **Play, Pause, Voltar, Stop, Colar e Limpar** ao lado do equalizador.
- **Área de texto** para colar ou digitar, com a palavra atual destacada durante a leitura.
- **Barra de status** com o estado, a contagem de palavras e caracteres e o tempo estimado de leitura.

## Compilar

    cd eLuka
    chmod +x build.sh
    ./build.sh --open      # gera build.noindex/eLuka.app

Ou no Xcode: Package.swift abre direto (File > Open), ou crie um projeto macOS App "eLuka" (SwiftUI) e arraste os 6 arquivos de Sources/eLuka. Se ativar App Sandbox, marque "User Selected File: Read/Write" (importar/exportar) em Signing & Capabilities.

## Atalhos

- ⌘↩ Play/Pause
- Esc Stop
- ⌘K Limpar texto
- ⌘O Importar .txt · ⌘E Exportar texto

## Comportamento

- Vozes neurais Microsoft (edge-tts, gratuitas, precisam de internet) em PT-BR/EN/IT/DE; o ./build.sh instala o motor em ~/Library/Application Support/eLuka/venv. Rode ./build.sh de novo para atualizar o edge-tts se o serviço mudar. Serviço não oficial da Microsoft.
- Português: só pt-BR (nada de Portugal). Vozes do sistema só aparecem se o motor Microsoft não estiver instalado (e, em português, só pt-BR).
- Vozes do sistema filtradas em PT/EN/IT/DE, agrupadas por idioma e gênero (AVSpeechSynthesisVoice.gender; se vier "não especificado", usa lista de nomes conhecidos).
- Mudar voz, velocidade, volume ou tom durante a leitura continua da palavra atual com o novo valor (em pausa, aplica ao continuar).
- Edição do texto é bloqueada enquanto lê/pausado, para os destaques não perderem o alinhamento.
- Vozes de efeito do macOS (Zarvox, Bells etc.) ficam fora da lista.
