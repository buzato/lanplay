# LANPlay

Responda em português do Brasil.

App de Remote Play do PS5 para Mac, iPhone e Apple TV (Swift/SwiftUI sobre libchiaki, pela ponte
em C em `Sources/CChiaki/bridge.c`).

## Versão para Windows (ROG Ally)

- O app Windows fica em `../lanplay-windows`, que tem o próprio `CLAUDE.md`.
- A ponte em C é compilada também para Windows. Ao mudar `bridge.c` ou a libchiaki, mantenha o
  código portável: `#ifdef _WIN32` para Winsock, sem getifaddrs nem AWDL.
- O Windows compila a ponte a partir do submódulo `lanplay/` de lá, preso num commit deste
  repositório. Depois de uma mudança assim: commit e push aqui, atualize o submódulo no Windows e
  publique a atualização do Windows. O passo a passo está no `CLAUDE.md` de lá. Isso não precisa
  de confirmação.
- Os dois repositórios são públicos no GitHub (`buzato/lanplay` e `buzato/lanplay-windows`, AGPL).
  Nunca faça commit de credenciais: tokens da PSN, npsso, a chave de assinatura, o token de leitura
  dos logs, `.signing`, `.cloudflare/`.
