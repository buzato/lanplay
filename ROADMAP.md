# Roadmap do LANPlay

Objetivo: ter no Mac tudo o que o PXPlay oferece de útil, com o foco do LANPlay em latência baixa e zero perda na rede local.

Referências: [PXPlay na App Store](https://apps.apple.com/us/app/pxplay-remote-play/id1638586503) e os recursos do [chiaki-ng](https://streetpea.github.io/chiaki-ng/updates/done).

Legenda: ✅ feito · 🚧 em andamento · ⬜ a fazer · ❌ fora do alcance

## Já feito

- ✅ Streaming 1080p60 com HEVC e decodificação por hardware
- ✅ Buffer UDP de 7 MB e thread de rede que nunca espera o decodificador
- ✅ Pareamento com o PS5 e ID da conta PSN dentro do app
- ✅ DualSense: botões, touchpad, vibração, giroscópio e gatilhos adaptativos
- ✅ Painel de diagnóstico (FPS do stream e estimativa do FPS do jogo, RTT, perda, descartes do Mac, regularidade dos quadros, Wi-Fi, AWDL)

## Fase 1: imagem

| | Item | Por que | Como |
|---|---|---|---|
| ✅ | **HDR** | O PXPlay anuncia HDR. A tela do MacBook Pro chega a 16× o branco de referência. | Pedir HEVC HDR (Main10, PQ) ao PS5 e ligar EDR na camada de vídeo. Painel mostra se o stream chegou em HDR. |
| ✅ | **Renderizador Metal** | Base para upscaling e controle do momento de exibição. | VTDecompressionSession → CVPixelBuffer → textura Metal → CAMetalLayer. |
| ✅ | **Super Resolution** | O PXPlay faz upscaling para 2K/4K. O stream é 1080p e a tela tem 4112×2658 pixels. | MetalFX Spatial Scaler sobre o renderizador Metal, com opção de desligar. |
| ✅ | **Ritmo de quadros** | O PXPlay deixa escolher entre menor latência e imagem mais estável. | Modo "imediato" (atual) e modo "suave", que alinha a exibição ao refresh de 120 Hz. |
| ❌ | **Resolução 1440p e 4K no PS5** | Testado: o PS5 só oferece o perfil 1920×1080 pelo Remote Play e recusa maiores ("AvCap failed to initialize video"). | A nitidez extra fica com o MetalFX. |

## Fase 2: entrada

| | Item | Como |
|---|---|---|
| ✅ | Mapeamento de botões | Tabela editável por controle, salva junto com as configurações. |
| ✅ | Vibração fina pelo cabo USB | O sinal de vibração do PS5 (áudio de 3 kHz) vai para os canais 3 e 4 do DualSense, que no USB é uma placa de som de 4 canais. O app tenta pôr o controle em 4 canais sozinho. No Bluetooth, o mesmo sinal vira vibração comum. |
| ✅ | Luz do controle | Cor mandada pelo jogo, cor fixa ou apagada (GCDeviceLight). |
| ✅ | Atalhos | Combinações no controle (ex.: PS + Options) para painel, tela cheia e sair. |
| ✅ | Teclado e mouse como controle | Teclas para botões e mouse para o analógico direito. |
| ✅ | Trackpad como touchpad | Gestos do trackpad do Mac viram toques no touchpad do DualSense. |
| ✅ | Controles de terceiros | Xbox e outros já funcionam pelo GameController. Falta emular o touchpad e o botão Create. |
| ✅ | Microfone (⌘M ou PS + □) | Enviar o microfone do Mac (ou do DualSense) para o PS5. |

## Fase 3: áudio

| | Item | Como |
|---|---|---|
| ✅ | Áudio espacial | Passar o áudio por AVAudioEnvironmentNode, com rastreamento de cabeça nos AirPods. |
| ✅ | Buffer de áudio ajustável | Escolher entre menor latência e menos cortes. |

## Fase 4: consoles e conexão

| | Item | Como |
|---|---|---|
| ✅ | Descoberta na rede | Achar o PS5 sozinho e mostrar se está ligado ou em repouso (discovery service da libchiaki). |
| ✅ | Acordar e conectar num clique | Enviar o wake-up e conectar quando o console responder. |
| ✅ | Reconexão automática | Voltar sozinho se a sessão cair. |
| ✅ | Vários consoles e PS4 | A estrutura já guarda uma lista. Falta testar PS4 e permitir editar. |
| ✅ | Jogar fora de casa | Login na PSN (tokens no Keychain, renovados sozinhos), ID do console pela conta, conexão por holepunch/RUDP da libchiaki. Fora da rede local, Conectar vai pela internet sozinho. |

## Fase 5: qualidade de vida

| | Item |
|---|---|
| ✅ | Configurações por console |
| ✅ | Captura de tela do stream (PS + Create; PNG ou HEIC HDR em Imagens/LANPlay) |
| ✅ | Exportar o histórico do painel de diagnóstico de uma sessão (CSV, uma linha por segundo) |
| ✅ | Ícone na barra de menus para acordar e conectar |

## Fase 6: ideias novas

Vindas da pesquisa no [PXPlay](https://streamingdv.github.io/pxplay/index.html), no [chiaki-ng](https://streetpea.github.io/chiaki-ng/print_page/), no Moonlight, no Steam Link, no Parsec e no app oficial da Sony, mais o que só o Mac permite. Esforço: P (horas), M (um dia), G (vários dias).

### Ganhos rápidos

| | Item | De onde | Esforço | Como |
|---|---|---|---|---|
| ✅ | **Modo Jogo do macOS** | Apple | P | Declarar `LSSupportsGameMode`/`GCSupportsGameMode`. Em tela cheia o macOS dobra a taxa do Bluetooth (controle e AirPods) e dá prioridade ao app. |
| ✅ | **Bateria do DualSense** no painel e aviso de bateria baixa | — | P | `GCDeviceBattery`. |
| ✅ | **Preencher / zoom / esticar** a imagem | chiaki-ng | P | A tela do MacBook é 16:10: hoje sobram faixas pretas em cima e embaixo. "Preencher" corta as laterais, "Esticar" deforma. |
| ✅ | **Desligar o AWDL durante o jogo** | diagnóstico próprio | P | Opção que pede a senha de administrador uma vez e religa ao sair. |
| ✅ | **Abrir já conectando** | chiaki-ng | P | Ao abrir o app, conecta (e acorda) o console favorito sem passar pela tela inicial. |

### Experiência de jogo

| | Item | De onde | Esforço | Como |
|---|---|---|---|---|
| 🧪 | **Interpolação de quadros** (experimental) | ideia própria | M | Jogo a 30 fps num stream de 60: cada quadro repetido vira uma imagem intermediária feita pelo interpolador de baixa latência do macOS 26 (`VTLowLatencyFrameInterpolation`, 11 ms em 1080p com a GPU livre, 17 ms com o stream rodando). Mostra os quadros no ritmo da tela; atrasa a imagem em um a dois quadros (16 a 33 ms) e age em todo quadro repetido (30 fps ou quedas de um jogo a 60). PS + R1 liga, compara lado a lado e desliga. Só SDR: o interpolador não aceita 10 bits. 60 → 120 fps nas telas ProMotion: ❌ não cabe. O interpolador faz ~115 imagens/s com a GPU livre e ~58/s com o stream rodando (17 ms cada); 60 → 120 precisa de 60/s, sem folga. |
| ✅ | **Teclado do PS5 pelo Mac** | Sony, chiaki | M | Quando o PS5 abre o teclado na tela (busca, chat, nome), o LANPlay mostra um campo de texto e envia o que você digitar no Mac. |
| ✅ | **Menu rápido durante o jogo** | chiaki-ng | M | Um atalho (L1 + R1 + L3 + R3, ou ⌘ J) abre um menu navegável pelo controle: microfone, zoom, ritmo, captura, clipe, painel, sair. |
| ✅ | **Configurações por jogo** | novo | M | A busca na rede diz qual jogo está rodando. O app aplica sozinho o perfil daquele jogo, por exemplo ritmo suave no GTA e imediato num jogo de tiro. |
| ✅ | **Clipes: salvar os últimos 30 s** | botão Create do PS5, Xbox | G | Guarda o vídeo que já chega comprimido (HEVC, sem recodificar) num buffer circular, mais o áudio, e grava um MP4 com um atalho. |
| ✅ | **Picture-in-Picture** | Apple | M | O jogo numa janelinha flutuante por cima de tudo, para acompanhar uma fila de partida ou um download enquanto usa o Mac. |
| ✅ | **Nitidez ajustável e brilho do HDR** | Moonlight, PXPlay | M | Filtro de nitidez (CAS) depois do MetalFX, ajuste do pico de brilho do HDR e mapeamento de tons para monitores externos sem HDR. |
| ✅ | **Escolher a tela** e tela cheia no monitor externo | Moonlight | P | Para jogar na TV ou no monitor ligado ao Mac. |

### Rede e conta

| | Item | De onde | Esforço | Como |
|---|---|---|---|---|
| ✅ | **Teste de rede** antes de jogar | Moonlight, Steam Link | M | Mede a latência, a perda e a banda até o console e recomenda o bitrate e o ritmo. |
| ✅ | **Conexão manual pelo IP público + UPnP** | PXPlay | M | Para quando a conexão pela PSN falha (NAT tipo 3): abre as portas no roteador por UPnP ou usa o redirecionamento manual. |
| ✅ | **Login alternativo pelo token "npsso"** e **várias contas PSN** | PXPlay | P | Quando a página de login não colabora, e para quem joga com mais de uma conta. |
| ✅ | **Modo só controle e modo só voz** | PXPlay, Sony | P | Conecta sem vídeo: o Mac vira um controle extra, ou só entra no chat de voz. |

### Integração com o Mac

| | Item | De onde | Esforço | Como |
|---|---|---|---|---|
| ✅ | **Atalhos e Siri** | Apple | M | Links `lanplay://` (conectar, acordar, repouso, controle, voz, sair, clipe, captura) para a ação Abrir URLs do app Atalhos; a Siri roda o atalho pelo nome. Ações nativas (App Intents) precisam do build do Xcode. |
| ✅ | **Status no Discord** | Parsec, PC | M | Mostra no Discord qual jogo você está jogando (o nome vem da busca na rede). |
| ✅ | **Histórico de sessões** com gráficos | Parsec | M | Duração, latência, perda e qualidade de cada sessão, para ver se a rede piorou. |
| 🧪 | **Versão para iPhone, iPad e Apple TV** | PXPlay | G | Feita, ainda sem teste com o console: `ios/` (XcodeGen), núcleo em `ios/LANPlayCore.xcframework` (libchiaki + Mbed TLS 3.6.8 + Opus 1.6.1, `scripts/build-ios-core.sh`). Reaproveita vídeo, áudio, controle, sessão, interpolação, clipes e PiP do Mac. Jogo em casa apenas: a conexão pela PSN fica para depois (precisa de curl, json-c e miniupnpc no iOS). A tela vira o touchpad. Falta: HDR na Apple TV (trocar o modo da TV) e assinar para rodar no aparelho. |

## Fora do alcance

- ❌ **Vibração fina do DualSense pelo Bluetooth**: o macOS não deixa apps enviarem esse sinal ao controle sem fio. Pelo cabo USB funciona (Fase 2); no Bluetooth o sinal vira vibração comum.
- ❌ **Alto-falante do DualSense**: o Remote Play não manda um canal separado para ele.
- ❌ **Co-op com dois controles na mesma sessão**: o Remote Play só aceita um controle por sessão.
- ❌ **Stream acima de 1080p**: o PS5 recusa (ver Fase 1).
