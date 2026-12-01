# LANPlay

Cliente gratuito e de código aberto de Remote Play para PS5 no Mac, iPhone, iPad e Apple TV,
focado em rede local. Usa a `libchiaki` do [chiaki-ng](https://github.com/streetpea/chiaki-ng) para o
protocolo e faz o resto em Swift. A versão para Windows (feita para o ROG Ally) está em
[lanplay-windows](https://github.com/buzato/lanplay-windows).

> Projeto independente, sem relação com a Sony Interactive Entertainment. PlayStation, PS4, PS5 e
> DualSense são marcas da Sony, citadas aqui só para dizer com o que o LANPlay é compatível.

## O que muda em relação aos clientes atuais

| Problema | O que o LANPlay faz |
|---|---|
| O chiaki-ng pede só 100 KB de buffer UDP. A 1080p60 isso enche em ~25 ms e o macOS descarta pacotes. | Buffer de 7 MB (`patches/0001-larger-udp-rcvbuf.patch`). |
| A decodificação roda na mesma thread que lê o socket. | O callback de vídeo só copia o quadro e volta. A decodificação roda em outra fila, por hardware (VideoToolbox). |
| Quadros esperam o relógio para aparecer. | Cada quadro é desenhado assim que decodifica. |
| Stream 1080p esticado numa tela de 4K. | Renderizador Metal próprio com upscaling MetalFX até a resolução real da tela. |
| Imagem sem HDR. | HDR10 do PS5 exibido em EDR nas telas XDR. |
| O macOS reduz a prioridade de apps (App Nap). | Atividade `latencyCritical` durante a sessão. |
| Não dá para ver de onde vem a perda. | Painel (⌘D) com FPS, RTT, perda de pacotes, quadros perdidos e recuperados, descartes do kernel, sinal e canal do Wi-Fi e estado do AWDL. |

O que vem pela frente está em [ROADMAP.md](ROADMAP.md).

## Compilar

```bash
scripts/build-lib.sh   # baixa e compila a libchiaki (só na primeira vez)
scripts/make-app.sh    # gera dist/LANPlay.app
open dist/LANPlay.app
```

Precisa de Xcode e Homebrew. Os testes rodam com `swift test`.

### iPhone, iPad e Apple TV

```bash
scripts/build-ios-core.sh   # libchiaki + Mbed TLS + Opus para iOS e tvOS (baixa os fontes e confere o SHA-256)
scripts/build-ios-app.sh    # gera os apps para os simuladores
```

Para rodar no aparelho, abra `apple/LANPlay.xcodeproj` no Xcode, escolha o seu time em Signing & Capabilities e rode. Nesta versão o jogo é só em casa (sem a conexão pela PSN); a tela do iPhone e do iPad vira o touchpad do controle.

## Parear o PS5

1. No app, **Parear PS5** → **Entrar na PSN**. Depois do login o navegador para numa página em branco: copie o endereço inteiro, cole no campo e clique em **Obter ID**.
2. No PS5: Configurações → Sistema → Reprodução Remota → **Vincular dispositivo**. Digite o IP do console e o código de 8 dígitos.

O pareamento fica salvo em `~/Library/Application Support/LANPlay/state.json`, legível só pelo seu usuário.

## Atalhos

No controle (segure PS e aperte):

- PS + L1: menu rápido
- PS + R1: interpolação (desligada, ligada, comparar lado a lado)
- PS + ✕: salvar clipe dos últimos 30 s
- PS + Create: capturar tela
- PS + Options: painel de diagnóstico
- PS + △: tela cheia
- PS + □: microfone
- PS + ○: sair do jogo

No Mac:

- ⌘J: menu rápido
- ⌘D: painel de diagnóstico
- ⌘I: ajuste da imagem (inteira, preencher, esticar)
- ⌘⌥I: interpolação
- ⌘⌥S: salvar clipe · ⌘⌥P: Picture in Picture · ⇧⌘S: capturar tela
- ⌘K: teclado e mouse como controle
- ⌃⌘F: tela cheia
- ⌘Esc: sair do jogo

Links para o app Atalhos e a Siri: `lanplay://conectar`, `acordar`, `repouso`, `controle`, `voz`, `sair`, `clipe`, `captura` (com `?console=Nome` para escolher o console).

## Apoiar

O LANPlay é gratuito. Se ele te ajuda, dá para pagar um café pelo link em Configurações → Integrações → Sobre.
Avisos de bug e ideias são bem-vindos nas [issues](https://github.com/buzato/lanplay/issues).

## Licença

AGPL-3.0 (veja [LICENSE](LICENSE)), a mesma da `libchiaki` do chiaki-ng, que é compilada a partir do
commit fixado em `scripts/build-lib.sh` com os patches de `patches/`. Quem distribuir uma versão
modificada precisa publicar o código dela também.
