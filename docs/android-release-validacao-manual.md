# InvTec Android — Instalação manual e validação pendente em aparelho físico

Release de referência: **1.4.1+9** — APK universal já buildado em
`build/app/outputs/flutter-apk/app-release.apk`, assinado com o keystore
de release real (não é o keystore de debug).

> **ATENÇÃO — leia antes de distribuir:** nenhuma etapa deste documento foi
> executada em aparelho físico real. Esta máquina não tem nenhum dispositivo
> Android conectado (`adb devices -l` retornou vazio). Tudo abaixo marcado
> como "pendência" é trabalho que falta fazer manualmente, nunca um
> resultado já confirmado.

## 1. Comparação de assinatura — NÃO FEITA, verificar manualmente

**Não foi possível comparar a assinatura deste APK com uma instalação
anterior do InvTec**, porque não há aparelho disponível nesta máquina para
consultar o certificado da instalação já existente (via
`adb shell pm list packages -f` + `apksigner verify --print-certs`, ou
equivalente). Isso é relevante porque o Android **recusa instalar um APK
assinado com um certificado diferente** do que já está instalado com o
mesmo `applicationId`, sem desinstalar antes (e desinstalar apaga dados
locais do app).

**Antes de distribuir esta release para os funcionários da SEMAD**, alguém
com acesso a um aparelho que já tenha uma versão anterior do InvTec
instalada precisa:

1. Tentar instalar o novo APK por cima da versão já instalada (sem
   desinstalar antes).
2. Se o Android aceitar a instalação como atualização (não pedir para
   desinstalar/reinstalar do zero), a assinatura está consistente — OK.
3. Se o Android recusar ou exigir desinstalar primeiro, a assinatura mudou
   em relação à instalação anterior — isso precisa ser investigado antes de
   distribuir (ex.: keystore de release trocado por engano), porque
   significaria perda dos dados locais de todos os funcionários que já
   usam o app.

## 2. Passo a passo — instalar o APK manualmente (sem Play Store)

O APK de release não vem de uma loja, então o Android trata a instalação
como "fonte desconhecida"/"apps desconhecidos". O nome exato da permissão
varia por versão do Android:

- **Android 8.0+ (comportamento atual, mais comum):** não existe mais um
  toggle único global. A permissão é concedida **por aplicativo
  instalador** (o app que abriu/está instalando o APK — geralmente o
  Gerenciador de Arquivos, o Chrome, ou o cliente de e-mail). Ao tentar
  abrir o APK, o Android mostra um aviso do tipo *"Por motivos de
  segurança, o telefone está configurado para bloquear a instalação de
  apps desconhecidos de [nome do app]"*, com um botão **"Configurações"**
  que leva direto para **Permitir desta fonte** — habilitar e voltar para
  instalar.
- **Android 7 e anteriores (pouco provável no parque de máquinas atual, mas
  possível em aparelhos mais antigos):** existe um toggle único em
  **Configurações → Segurança → Fontes desconhecidas**, que precisa ser
  habilitado antes de abrir o APK (não há prompt contextual por app).

Passo a passo completo:

1. **Transferir o APK para o aparelho.** Qualquer um destes métodos
   funciona:
   - Cabo USB (copiar o arquivo `app-release.apk` para a pasta
     Download do aparelho).
   - Anexar em um e-mail e abrir o anexo no aparelho.
   - Subir para um link direto de download (ex. Supabase Storage, Google
     Drive) e baixar pelo navegador do aparelho.
2. **Habilitar "Instalar apps desconhecidos"** para o app usado no passo
   anterior (Gerenciador de Arquivos, Chrome, Gmail, etc.), seguindo a
   variação de Android descrita acima.
3. **Abrir o arquivo** do APK no gerenciador de arquivos (ou tocar na
   notificação de download, se baixado pelo navegador).
4. **Confirmar a instalação** na tela de revisão de permissões que o
   Android mostra (nome do app, ícone, permissões solicitadas) — tocar em
   "Instalar".
5. Aguardar a instalação terminar e tocar em **"Abrir"**, ou localizar o
   ícone "InvTec" na tela inicial/gaveta de apps.
6. Se já existir uma versão anterior instalada, revisar a seção 1 acima
   antes deste passo — o Android pode pedir para desinstalar a versão
   atual se a assinatura não bater.

## 3. Cenários que PRECISAM de validação manual em aparelho físico real

Nenhum dos itens abaixo foi testado. São pendências — não resultados.
Precisam ser confirmados em um aparelho Android físico real antes de
considerar esta release validada para distribuição:

1. **Login no Supabase** — autenticação com sessão real (não fake/mock),
   confirmando que o token é obtido e persiste entre reaberturas do app.
2. **Consulta/listagem de patrimônios** — carregar a lista real contra o
   banco de produção/homologação, com paginação e filtros funcionando.
3. **Busca por tombamento** — tanto o tombamento atual quanto o histórico
   (tombamentos antigos que o patrimônio já teve), confirmando que ambos
   resolvem para o patrimônio correto.
4. **Scanner via câmera real** — leitura de um código de barras/QR físico
   impresso em uma etiqueta de patrimônio real (não um mock de câmera),
   confirmando foco, iluminação e resolução de leitura em condições reais
   de uso.
   - **4a. Pipeline de captura de quadro para OCR, especificamente — NÃO
     validado em hardware real.** A captura (`RenderRepaintBoundary.
     toImage()`/`toByteData(png)` sobre o preview da câmera, em
     `PatrimonioScannerPage._obterQuadroPreview`) foi revisada no código
     (técnica padrão do Flutter, documentada, já usada no ecossistema para
     capturar qualquer subárvore de widgets — não foi inventada para este
     projeto) e tem cobertura de teste de widget/unitária com uma fonte de
     captura FALSA injetada (ver `patrimonio_scanner_providers.dart`,
     `scannerCapturaQuadroPreviewProvider`) — ou seja, os testes
     automatizados comprovam o FLUXO/decisão do orquestrador diante de
     bytes já prontos, nunca a captura real em si. O que **não** foi
     verificado, por falta de aparelho Android conectado nesta sessão:
     - Se `toImage()` sobre o `RepaintBoundary` que envolve o `MobileScanner`
       realmente rasteriza o conteúdo da textura de câmera (não um quadro
       em branco/preto) logo nos primeiros tiques após abrir a tela, antes
       do primeiro frame de preview ter sido pintado.
     - Orientação/rotação dos bytes capturados em aparelhos reais (o
       preview já vem rotacionado pelo próprio `mobile_scanner` para a
       tela, mas isso nunca foi confirmado lado a lado com o texto
       reconhecido pelo ML Kit em um aparelho físico).
     - Desempenho de chamar `toImage()` a cada 450ms (produção) em
       hardware real, sobretudo em aparelhos de entrada/intermediários —
       risco de jank/instabilidade do preview ou de aquecimento, nunca
       medido.
     - Se o `TextRecognizer` do ML Kit realmente reconhece o número
       impresso em condições reais (distância, ângulo, iluminação, foco) a
       partir desses quadros — testado nesta rodada só com `RecognizedText`
       sintético injetado, nunca com uma imagem real de etiqueta.
     Nenhuma destas afirmações foi comprovada; são pendências explícitas,
     não resultados.
5. **Exibição de localizações/gerências** — confirmar que os nomes e a
   hierarquia de localização/gerência aparecem corretamente na tela de
   detalhe do patrimônio.
6. **Navegação geral do app** — trocar de tela, usar o botão/gesto
   "voltar" do Android, e confirmar que os controles de UI aparecem/somem
   de acordo com a permissão do usuário logado.
7. **"Ajuste Direto de Patrimônio" exclusivo ADMIN** — logar com um
   usuário ADMIN e confirmar que o botão "Ajustar gerência/localização"
   aparece na tela de detalhe do patrimônio e abre a tela de ajuste
   direto corretamente.
8. **Bloqueio do Ajuste Direto para GESTOR/CONSULTA** — logar com um
   usuário GESTOR e, separadamente, com um usuário CONSULTA, e confirmar
   que **nenhum** controle de ajuste direto aparece na tela de detalhe do
   patrimônio para esses perfis.
9. **Comportamento com erro de conexão (sem internet)** — desligar
   Wi-Fi/dados móveis do aparelho e confirmar que o app mostra mensagens de
   erro claras e compreensíveis ao tentar logar/consultar dados, sem
   crash, sem tela branca, sem travar indefinidamente em um indicador de
   carregamento.

## 4. Atualização automática (em implementação paralela) também vai exigir validação manual

Em paralelo a esta tarefa, está em implementação um fluxo de **atualização
automática do Android via manifest hospedado no Supabase** (verificação de
nova versão disponível e download/instalação assistida). Essa
funcionalidade **ainda não está pronta** e não foi avaliada neste
documento. Quando estiver pronta, ela também vai exigir uma rodada própria
de validação manual em aparelho físico real (detecção de versão nova,
download, instalação, e confirmação de que o app atualizado abre e
mantém os dados/sessão locais) — este documento não cobre esse fluxo, que
deve receber sua própria checklist quando a implementação for concluída.
