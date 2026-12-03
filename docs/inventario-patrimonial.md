# Módulo de Inventário Patrimonial — andamento

> **Atualização 2026-12-03:** o status abaixo é histórico. O esquema do Inventário está em produção, incluindo `20261126100000` a `20261128110000`; a
> homologação **documental** (PDF, JSON, TXT) foi concluída. O fluxo pela interface (Android/Windows), o scanner/offline em aparelho e o caderno de evidências
> **não** foram homologados. Ver `supabase/manual/implantacao/M2_LEIA-ME.md`.

**Status:** Fases 1 a 5 (banco) preparadas e testadas localmente. NADA aplicado em produção.
Aplicação futura, nesta ordem: `20261117100000_add_inventario_fundacao.sql`,
`20261117110000_add_inventario_bloqueio.sql`, `20261118100000_add_inventario_conferencia.sql`,
`20261119100000_add_inventario_painel.sql`, `20261120100000_add_inventario_consolidacao.sql`,
`20261120110000_add_inventario_aprovacao.sql`, `20261121100000_add_inventario_aprovacao_revisoes.sql`, `20261122100000_add_inventario_equipe_leitura.sql`, somente com autorização explícita.

## Mapa técnico
**Reaproveitado:** `setores` (= gerência; GETEC identificada por `setores.id`), `localizacoes`,
`patrimonios` (texto em `numero_patrimonio`, zeros preservados), `movimentacoes`, posse
(`posse_atual_nome`), `permissions/role_permissions/user_permissions` + `private.has_permission`,
`private.has_perfil`, padrão RPC `SECURITY DEFINER` + `set search_path=''` + tabelas imutáveis por trigger.
Existente e NÃO alterado: "Inventário rápido" (`/patrimonios/inventario-rapido`, scanner em lote),
que continua funcionando; a conferência de campanha será um modo novo do scanner (Fase 3).
**Criado:** tabelas `inventarios`, `inventario_escopo_versoes`, `inventario_escopo_itens`,
`inventario_fotografia_itens`, `inventario_equipe`, `inventario_eventos`, `inventario_bloqueios`,
`inventario_excecoes_bloqueio`, `inventario_excecoes_uso`.

## Permissões novas
`inventario.view` (todos), `inventario.manage` (ADMIN, GESTOR), `inventario.conferir`
(ADMIN, GESTOR, OPERADOR), `inventario.bloqueio_global` (ADMIN; GESTOR só por override explícito).
Equipe não concede permissão: revisor/aprovador precisam ser ADMIN/GESTOR.

## RPCs (todas com checagem no servidor)
`inventario_previa_escopo`, `abrir_inventario`, `revisar_escopo_inventario` (só ADMIN; prévia com
`p_confirmar=false`; justificativa ≥10 caracteres; nova versão), `definir_equipe_inventario`,
`ativar_bloqueio_inventario`, `suspender_bloqueio_inventario`, `registrar_excecao_bloqueio` (só ADMIN),
`alterar_status_inventario` (SUSPENDER/RETOMAR por ADMIN/GESTOR; CANCELAR só ADMIN).

## Bloqueio
Triggers em `movimentacoes` (INSERT) e `patrimonios` (INSERT/UPDATE de setor, localização, status,
tombamento, responsável) cobrem RPCs, SEI, importações, ajuste direto e apps antigos. Posse não é bloqueada.
GERENCIA: origem/destino/setor atual = gerência da campanha. GLOBAL: qualquer gerência.
Exceção do ADMIN: janela justificada (1–240 min) e cada uso é auditado. Cancelar libera só os bloqueios da campanha.
Ativar o bloqueio toma `LOCK SHARE ROW EXCLUSIVE` (corrida). `auth.uid()` nulo (manutenção) não tem exceção.

## Decisões a confirmar
- Campanha ativa conflitante = mesma gerência com períodos sobrepostos em EM_ANDAMENTO/SUSPENSO/EM_CONSOLIDACAO.
- Revisão de escopo reavalia critérios contra os dados ATUAIS; bens que entram ganham fotografia do momento
  (`versao_origem` > 1), nunca reconstrução do passado.
- Bloqueio GLOBAL barra toda movimentação patrimonial, não só a de bens em campanha.

## Fase 3 — Conferência (banco)
Tabelas: `inventario_sessoes`, `inventario_leituras` (imutável), `inventario_leitura_anulacoes`,
`inventario_encontrados` (derivada, 1 linha por patrimônio único), `inventario_divergencias`,
`inventario_divergencia_revisoes`.
RPCs: `abrir_sessao_inventario`, `encerrar_sessao_inventario`, `enviar_leituras_inventario`
(lote ≤ 500, item a item), `revisar_divergencia_inventario` e `anular_leitura_inventario`
(ADMIN/GESTOR), `inventario_indicadores` (contrato de contagem; painel é Fase 4).

**Contrato para o app (Fase 3 Flutter/offline):**
- O servidor só conhece leituras ENVIADAS. Lista reservada, fila offline e envio parcial vivem no
  dispositivo; o envio parcial é um lote com subconjunto. Id da leitura/sessão = UUID gerado no dispositivo.
- Item: `{id, tombamento, metodo(CODIGO_BARRAS|OCR|MANUAL), lido_em, versao_escopo?, setor_observado_id?,
  localizacao_observada_id?, estado_conservacao?, justificativa_conservacao?, observacao?}`.
- Resposta por item: `ACEITA | DUPLICADA | REJEITADA(motivo)`; `resultado` e `aceite`; `versao_defasada`.
  Item DUPLICADA = já recebido, pode sair da fila local. REJEITADA com motivo ≠ ERRO_INTERNO = corrigir.
- Campanha SUSPENSA recusa o lote inteiro (55000/INVENTARIO_SUSPENSO): manter dados locais e tentar depois.
- Campanha FINALIZADA/APROVADA/DEVOLVIDA/CANCELADA: leitura preservada como EVIDENCIA_POSTERIOR (não conta).
- Debounce de leitura repetida da câmera é responsabilidade do cliente.

**Regras:** resultado ∈ ENCONTRADO, DIVERGENTE_LOCALIZACAO (setor ou localização observados ≠ cadastro),
OUTRA_GERENCIA, NAO_IDENTIFICADO, FORA_DO_ESCOPO. Encontrado com divergência conta em "encontrados" uma
só vez e fica pendente de revisão. Conflito entre conferências (observações diferentes do mesmo bem)
gera divergência própria. Comparação de tombamento é exata (texto normalizado; zeros preservados);
busca por tombamento histórico não implementada. Conferir nunca altera `patrimonios`/`movimentacoes`.
Leitura é validada contra o escopo VIGENTE no recebimento; leituras antigas ficam marcadas como defasadas.
Bem que sai do escopo por revisão deixa de contar, mas suas leituras permanecem. Leitura anterior à
entrada de um bem no escopo não é reclassificada automaticamente (precisa nova leitura) — pendência.
Correção = anulação auditada (a leitura original permanece).
Visibilidade (RLS): `inventario.view` lê tudo de leitura; só RPCs gravam.
Fotos: não implementadas; contrato futuro = tabela referenciando `inventario_leituras.id`.

## Fase 4 — Acompanhamento (banco)
Fonte única de contagem: view interna `private.v_inventario_encontrados_vigentes` (patrimônio único, escopo
VIGENTE, ≥1 leitura contabilizável não anulada, + `com_divergencia`). Indicadores, progresso por localização
e pendentes usam a mesma regra. Duplicadas, anuladas, evidências posteriores, fora do escopo, outra gerência,
não identificadas e (por construção) leituras só locais/offline não distorcem "encontrados".
RPCs de leitura (todas exigem `inventario.view`; listagens em SECURITY INVOKER = RLS vale; teto 200/página):
- `inventario_indicadores(inv)` (estendida; chaves antigas mantidas) + `percentual_conferido`, `versao_escopo`,
  `status`, `divergencias_em_analise` (=ENCAMINHADA), `divergencias_confirmadas`, `leituras_validas`, `leituras_anuladas`.
- `inventario_progresso_por_localizacao(inv)` (localização da fotografia, estável na campanha).
- `inventario_sessoes_resumo(inv, status?, user?, limite, offset)`: funcionário, estado, leituras enviadas/válidas,
  patrimônios distintos, ocorrências, última leitura.
- `inventario_evolucao_conferencia(inv, 'hora'|'dia', de?, ate?)`: válidas, novos únicos e acumulado, por recebimento no servidor (≤1000 períodos).
- `inventario_evolucao_escopo(inv)`: por versão — previstos DA VERSÃO, encontrados até o fim da janela da versão,
  percentual; versões nunca se misturam; a vigente coincide com `inventario_indicadores`.
- `inventario_listar_leituras` (filtros: localização observada, patrimônio, prefixo de tombamento, funcionário,
  resultado, aceite, período, anuladas; keyset por `(recebido_em, id)`), `inventario_listar_pendentes`
  (a partir da fotografia; keyset por `(numero_patrimonio, patrimonio_id)`), `inventario_listar_divergencias`.
  Devolva o cursor exatamente como recebido (microssegundos importam). Prefixo: `%` e `_` do usuário são escapados.
- Índices novos (6): cursor/usuário/tombamento das leituras, localização/número da fotografia, cursor das divergências.
**Tempo real:** publicadas em `supabase_realtime`: `inventarios`, `inventario_encontrados`, `inventario_sessoes`,
`inventario_divergencias`, `inventario_bloqueios` (NÃO `inventario_leituras`: volume e tombamentos). Todas têm RLS com
`inventario.view`; o Realtime filtra por assinante. Contrato do painel: assinar com filtro `inventario_id=eq.X` e, a cada
evento (debounce ~1 s), refazer `inventario_indicadores`. Eventos não carregam contagem pronta.
Limites: o aumento de tráfego do Realtime com muitos assinantes não foi medido; histórico por versão usa as anulações
ATUAIS (anular depois altera séries passadas).

## Fase 5 — Consolidação, finalização e aprovação (banco)
**Estados** (trigger no banco + RPCs): EM_ANDAMENTO → SUSPENSO | EM_CONSOLIDACAO | CANCELADO; SUSPENSO → EM_ANDAMENTO |
CANCELADO; EM_CONSOLIDACAO → FINALIZADO | EM_ANDAMENTO (só ADMIN, reverter) | CANCELADO; FINALIZADO → APROVADO | DEVOLVIDO;
DEVOLVIDO → FINALIZADO (nova revisão documental verificada) | CANCELADO; APROVADO e CANCELADO são terminais.
**RPCs:** `iniciar_consolidacao_inventario`, `reverter_consolidacao_inventario` (ADMIN), `declarar_pendencias_sessao`,
`inventario_prontidao_finalizacao`, `finalizar_inventario(inv, excepcional, justificativa, ressalvas)`,
`inventario_resultado_final`, `inventario_listar_resultado_itens`, `registrar_correcao_posterior_inventario`,
`aprovar_inventario`, `devolver_inventario`, `submeter_revisao_inventario`; só service_role:
`registrar_documento_inventario`, `confirmar_integridade_documento_inventario`.
Nova permissão `inventario.aprovar` (ADMIN, GESTOR).

**Consolidação:** ADMIN/GESTOR iniciam (idempotente, auditado); novas sessões são recusadas; sessões existentes seguem
enviando (contam). A prontidão lista sessões abertas, pendências DECLARADAS pelos dispositivos
(`declarar_pendencias_sessao`: declaração do aparelho, não verificável; a gestão só pode zerar, com motivo) e divergências
PENDENTES. O servidor NUNCA afirma que os dispositivos estão sincronizados (`sincronizacao_dispositivos_verificavel=false`).
**Finalização:** transação única, serializada com o envio por lock da linha do inventário (envio=FOR SHARE, finalizar=FOR UPDATE):
leitura em curso entra inteira antes do fechamento; a que espera vira EVIDENCIA_POSTERIOR. Normal: sem sessão aberta, sem
envio pendente declarado, sem divergência PENDENTE (encaminhadas = "em análise" não bloqueiam). Excepcional: só ADMIN,
justificativa ≥ 20 caracteres, só com pendências, que ficam registradas; sessões abertas são encerradas. Congela
(`inventario_resultados`, `inventario_resultado_itens`, imutáveis): versão do escopo, indicadores, resultado por bem
(ENCONTRADO_SEM_DIVERGENCIA | ENCONTRADO_COM_DIVERGENCIA | NAO_ENCONTRADO — não encontrado é resultado legítimo) e hash SHA-256
do resultado. Libera só os bloqueios da campanha. Não toca `patrimonios`/`movimentacoes`.
Depois de finalizada: anulação, revisão de divergência e de escopo são recusadas (RESULTADO_CONGELADO); correções vão para
`inventario_correcoes_posteriores` (documentais, não alteram o resultado); leituras tardias = evidência posterior (identidade,
origem e horário originais; não alteram resultado, não reabrem, não tocam documento).

**Histórico (Fase 4 revisada):** `inventario_evolucao_escopo` e `inventario_evolucao_conferencia` agora trazem colunas
separadas: *época* (só anulações já registradas até o fim da janela) e *reprocessado* (todas as anulações de hoje). Colunas
renomeadas (contrato da Fase 4 substituído; ainda sem consumidor nem produção). `inventario_indicadores` = visão ATUAL;
`inventario_resultado_final` = visão CONGELADA.

**Documentos e aprovação (contrato):** tabelas `inventario_documentos` e `inventario_aprovacoes`. Só o fluxo confiável
(service_role; futura Edge Function) registra documento: o objeto precisa existir em `storage.objects` (bucket
`inventario-documentos`) com o tamanho informado, e o hash do resultado informado deve igualar o congelado; o app não registra
documento nem envia hash. Depois, uma 2ª passagem (`confirmar_integridade_documento_inventario`) recalcula o hash do arquivo.
`aprovar_inventario` exige: estado FINALIZADO, documento RELATORIO_GERAL da última revisão, integridade confirmada, ligado ao
resultado congelado, política da campanha (EXIGE_OUTRO_APROVADOR compara com `auth.uid()` de quem finalizou). Sem artefato
verificado a aprovação é IMPOSSÍVEL (hoje nenhum fluxo registra documentos). Devolução (motivo ≥10) não reabre leituras;
nova revisão documental só volta a FINALIZADO por `submeter_revisao_inventario` e exige nova aprovação; versões anteriores
ficam preservadas. Aprovação é INTERNA ao InvTec, não é assinatura nem homologação externa.
**Fotos:** campanha com política de fotos ≠ OPCIONAIS não pode ser aberta nem finalizada (nem excepcionalmente) até existir
armazenamento e verificação reais (`private.inventario_fotos_suportadas()`).
**Decisões a confirmar:** divergência PENDENTE bloqueia a finalização normal; qualquer ADMIN/GESTOR com `inventario.aprovar`
pode aprovar (equipe APROVADOR não restringe); [corrigido na Fase 5.1: revisões após a aprovação têm fluxo próprio de aprovação]; `storage.objects` legível pelo dono da função em produção deve ser confirmado na etapa de PDFs.

## Fase 5.1 — Aprovação de revisões documentais (banco)
**Motivo:** na Fase 5, APROVADO era terminal e uma revisão posterior (V2…) podia ser registrada, mas nunca aprovada.
**Solução (migration aditiva `20261121100000`, sem alterar tabelas nem a máquina de estados):** a campanha continua terminal
em APROVADO; a aprovação passa a ser controlada NO DOCUMENTO. O resultado físico congelado nunca muda.
- `aprovar_inventario` (reescrita): 1ª aprovação FINALIZADO → APROVADO; com a campanha já APROVADA aprova uma revisão pendente
  (verificada, última revisão, mesmo hash de resultado) sem mudar o estado da campanha. Política EXIGE_OUTRO_APROVADOR continua
  valendo (compara com quem finalizou). Idempotente (informa `e_versao_vigente`).
- `devolver_inventario` (reescrita): campanha FINALIZADA → DEVOLVIDO (como antes); campanha APROVADA permanece APROVADA e só a
  revisão fica DEVOLVIDA. A versão aprovada não pode ser devolvida.
- `submeter_revisao_inventario`: em campanha APROVADA não muda estado; informa a revisão pendente verificada.
- Novas leituras (`inventario.view`): `inventario_versoes_documentais(inv, tipo)` — por revisão:
  APROVADA_VIGENTE | APROVADA_SUPERADA | DEVOLVIDA | SUBSTITUIDA_ANTES_DA_DECISAO | PENDENTE_VERIFICACAO | PENDENTE_APROVACAO;
  `inventario_situacao_documental(inv, tipo)` — versão aprovada vigente × revisão pendente, total de versões.
- "Vigente" = decisão APROVADO mais recente do tipo (derivada de `inventario_aprovacoes`, imutável; sem coluna mutável).
  A V1 aprovada permanece com aprovador, data, documento e hash; registrar nova revisão antes da decisão marca a pendente anterior
  como SUBSTITUIDA, nunca uma aprovada. Aprovação × registro de revisão se serializam pela linha do inventário.
Decisões confirmadas: divergência pendente bloqueia finalização normal; excepcional só ADMIN; ADMIN/GESTOR com
`inventario.aprovar` aprovam; o papel APROVADOR da equipe é só informativo; fotos seguem bloqueadas até haver infraestrutura real.

## Fase 6A — Interface Flutter (Android e Windows)
**Estado:** implementada e testada com repositório FAKE e HTTP simulado. **A integração real com um PostgreSQL de
homologação AINDA NÃO foi exercitada**; nenhuma migration do inventário está em produção e o app não deve ser apontado
para produção para estes fluxos.
**Migration de apoio (aditiva, `20261122100000`):** `inventario_listar_equipe` (nomes da equipe a quem tem `inventario.view`) e
`inventario_candidatos_equipe` (candidatos à equipe para ADMIN/GESTOR). Motivo: `profiles` só é legível por ADMIN/próprio usuário.
**Código** (`lib/features/inventario/`): `domain/` (modelos tipados + contrato `InventarioRepository`), `data/`
(`InventarioRepositorySupabase`, mapeador de erros), `presentation/` (providers Riverpod, permissões, páginas e abas em
`widgets/`). Rotas `/inventario`, `/inventario/novo`, `/inventario/:id`; item "Inventário" no menu (visível a todos os
perfis; a tela recusa sem `inventario.view`). O "Inventário rápido" (`/patrimonios/inventario-rapido`) não foi tocado.
**Telas:** Visão geral (campanhas, estado, progresso); Nova campanha (GETEC por `setores.id`, critérios, prévia dos bens,
políticas, bloqueio, equipe, confirmação com quantitativo); Detalhe com abas Resumo, Acompanhamento (progresso por localização,
versões do escopo época × reprocessado, evolução, sessões), Divergências (revisão), Pendentes, Leituras (cursor), Equipe, Escopo
(revisão só ADMIN, prévia + justificativa), Bloqueios, Histórico e Documentos.
**RPCs integradas:** `inventario_previa_escopo`, `abrir_inventario`, `ativar_bloqueio_inventario`,
`suspender_bloqueio_inventario`, `definir_equipe_inventario`, `revisar_escopo_inventario` (prévia `p_confirmar=false`),
`alterar_status_inventario` (suspender/retomar/cancelar), `revisar_divergencia_inventario`, `inventario_indicadores`,
`inventario_progresso_por_localizacao`, `inventario_sessoes_resumo`, `inventario_evolucao_conferencia`,
`inventario_evolucao_escopo`, `inventario_listar_leituras|pendentes|divergencias`, `inventario_prontidao_finalizacao`,
`inventario_resultado_final`, `inventario_situacao_documental`, `inventario_listar_equipe`, `inventario_candidatos_equipe`;
tabelas lidas por RLS: `inventarios`, `inventario_bloqueios`, `inventario_eventos`.
**Tempo real:** um canal por campanha (`inventario_encontrados`, `inventario_sessoes`, `inventario_divergencias`,
`inventario_bloqueios` filtrados por `inventario_id`; `inventarios` por `id`). Eventos são só sinal: agrupados em 1 s viram UMA
recarga; ao reconectar também recarrega; há botão "Atualizar" (recria o canal). O indicador da tela diz só "atualização automática"
— não afirma conexão confirmada. Cursor das listagens = texto exato do servidor (microssegundos).
**Deliberadamente SEM interface (indisponível):** consolidar, finalizar, aprovar/devolver, geração/baixa de documentos, exceção
administrativa ao bloqueio, scanner de campanha, fila offline, fotografias. Fechamento e documentos são somente consulta, com aviso.
Políticas que exigem fotos aparecem desativadas com explicação (o servidor também recusa).
**Pendências para homologação:** apontar um ambiente Supabase com as migrations 20261117–20261122; validar fluxo ponta a ponta
(criar, equipe, bloqueio, estados, Realtime com RLS, nomes via RPC); confirmar publicação Realtime e filtros; testar em aparelho
Android e janela Windows reais; confirmar que `minhas_permissoes` devolve as chaves `inventario.*`.

## Fase 6B — Scanner de inventário, offline e sincronização (Flutter)
**Validação real da 6A:** NÃO realizada (sem Docker/Supabase CLI; download do PostgREST bloqueado). Ver
`docs/inventario-homologacao.md` (runbook + teste real pulado por padrão em `test/integracao_real/`).
**Código:** `lib/features/inventario/conferencia/` — `domain/` (modelos locais, `ConferenciaServico`, debounce,
exportação TXT/PDF), `data/conferencia_store.dart`, `presentation/` (início, sessão, lista). Contratos remotos em
`domain/conferencia_remoto.dart`; o repositório ganhou `abrirSessao`, `encerrarSessao`, `enviarLeituras`,
`declararPendencias`. Rotas: `/inventario/:id/conferir`, `.../conferir/:sessaoId`, `.../lista`. Entrada: card
"Conferência patrimonial" no Resumo da campanha. **O scanner existente (`PatrimonioScannerPage`), o Inventário rápido e o
orquestrador/OCR não foram modificados**: a conferência é uma página nova que reutiliza só o componente de câmera
(`mobile_scanner`). Limitação: sem OCR/estabilizador nesta tela (câmera de código de barras + digitação).
**Armazenamento offline:** diário JSON-Lines por sessão, append-only com `flush`, em pasta privada por usuário
(`<apoio do app>/inventario_conferencia/<userId>/<sessão>.jsonl`); sem dependência nativa nova. Linhas truncadas são ignoradas e o
diário é reescrito limpo (bug real achado em teste: um append após cauda truncada perdia a leitura). Sem criptografia em repouso.
Troca de usuário: pasta diferente, nada é apagado; aviso de pendências de outro usuário.
**Estados da leitura:** reservada → aguardandoEnvio → enviando → confirmada | duplicada | requerAtencao | evidenciaPosterior (| descartada).
"Enviando" é gravado ANTES da chamada; após queda do app volta a aguardandoEnvio com o MESMO UUID (o servidor deduplica).
Só confirmada/duplicada contam como aceitas; leitura local nunca é oficial.
**Envio:** lotes ≤ 500, item a item (rejeição não derruba as demais), trava contra sincronização simultânea, backoff
(5 s × 2^n, teto 5 min), campanha SUSPENSA devolve a tentativa e adia 5 min, falta de permissão trava o envio da sessão (dados mantidos),
campanha encerrada → evidência posterior. Automático: envia ao confirmar + a cada 10 s. Reservado: nada sai sozinho; envio de selecionadas ou de todas.
**Remoção/edição locais** só para leitura que o servidor com certeza não tem (nunca tentada ou rejeitada); leitura já tentada (pode ter
chegado) ou aceita não é alterada/removida (anulação é administrativa).
**Encerramento:** parar câmera ≠ pausar ≠ encerrar no servidor. Com leituras só no aparelho, encerrar exige decisão; mantendo, a sessão fica
"encerrada com leituras a enviar", o servidor recebe `declarar_pendencias_sessao(N)` e, quitada, (0). Descarte só por ação separada
(digitar DESCARTAR) e nunca de leituras já tentadas. Abrir sessão NOVA exige conexão; sessão aberta continua offline.
**Exportação:** TXT e PDF da sessão (qualquer modo), com aviso de que só "Confirmada" é oficial. PDF usa Helvetica (acentos Latin-1; não conferido visualmente).
**Não implementado (próximas etapas):** fotografias, relatório definitivo, OCR na conferência, criptografia local, dashboard de produtividade no aparelho.
**Pendências:** validação real contra Supabase (inclui Realtime/RLS), teste em aparelho Android (câmera real) e janela Windows, leitor USB.

## Testes (Postgres isolado)
`supabase/tests/inventario_f12_test.mjs` — 60 PASS. `supabase/tests/inventario_f3_test.mjs` — 73 PASS
(idempotência, parcial, concorrência, divergências, escopo/versões, suspensa/cancelada, permissões).
`supabase/tests/inventario_f4_test.mjs` — 66 PASS. `supabase/tests/inventario_f5_test.mjs` — 132 PASS (fixture de `storage.objects` só no teste); Fase 3 atualizada para 74 (finalização real). `supabase/tests/inventario_f51_test.mjs` — 43 PASS (revisões documentais). `supabase/tests/inventario_f6a_test.mjs` — 7 PASS (RPCs de equipe da Fase 6A). Flutter: `test/features/inventario/` (modelos, mapeador de erros e adaptador com HTTP simulado: 23; telas, permissões, estados, paginação, tempo real, criação e layouts celular/desktop: 41). Regressão da posse: 46 PASS.

## Pendente
Fotografias; relatório definitivo/PDFs institucionais e Edge Function que registra documentos; consolidar/finalizar/aprovar na interface;
exceção administrativa ao bloqueio na interface; validação real Flutter ↔ Supabase (Realtime/RLS); testes em aparelho.

## Fase 6B.1 — Integração real e correções críticas
Ver `docs/inventario-homologacao.md`. Resumo: integração real NÃO validada (sem ambiente de homologação); diário local agora
**cifrado (AES-256-GCM, chave no armazenamento seguro)** com migração, quarentena e avisos — não verificado em aparelho;
PDF/TXT das listas com **Roboto (Unicode)** e conteúdo verificado pelo PDFium; checklist de hardware; teste real ampliado (pulado).


## Fase 6C — Evidências, documentação definitiva e aprovação

> Estado: implementada e testada **localmente** (fakes, PostgreSQL isolado, PDFium). **Nada foi aplicado em produção, nenhuma Edge Function foi implantada, o Storage real nunca foi exercitado.** Ver `docs/inventario-homologacao.md`.

### 6C.1 — Fotografias/evidências
- **Migration** `20261123100000_add_inventario_evidencias.sql`: tabelas `inventario_evidencias` (uma linha por foto confirmada, imutável) e `inventario_evidencia_excecoes` (justificativa de ausência de foto + revisão administrativa); bucket **privado** `inventario-evidencias` (8 MB; jpeg/png/webp) criado por `private.inventario_configurar_storage()` **somente se o Storage existir** (idempotente). Políticas de `storage.objects`: INSERT só no próprio caminho `<inventario>/<usuário>/<sessão>/<id>.<ext>` com `inventario.conferir`; SELECT só para o dono e para quem tem `inventario.view`; **sem UPDATE/DELETE** para clientes.
- **Política de fotos da campanha** (`politica_fotos`): `OPCIONAIS`, `OBRIGATORIAS` (todo bem lido), `CONDICIONAIS` (condição RUIM/possivelmente inservível), `PERSONALIZADAS`. Só são aceitas se o Storage + bucket privado existirem (DB decide). Uma foto obrigatória só está **cumprida depois da confirmação do servidor** (`registrar_evidencia_inventario` confere o objeto no Storage, tamanho e dono). Dispensa com justificativa (quando a política permite) vai a revisão do ADMIN/GESTOR. Finalização normal fica bloqueada por exigências pendentes; a excepcional registra a pendência no resultado congelado.
- **Flutter**: painel de fotos na conferência (até 5 por leitura; etiqueta, equipamento, dano, outra), câmera no Android / seleção de arquivo no Windows (nunca galeria pública), redimensionamento/compressão em isolate, armazenamento **cifrado** (AES-256-GCM, mesma chave por usuário do diário), associação estável leitura↔foto, sobrevive a reinício, upload **independente, retomável e idempotente** (flag `subiu`), estados `pendente / enviando / arquivoEnviado / confirmada / requerAtencao`, isolamento por usuário, sem remoção silenciosa, chave perdida/corrupção → quarentena com aviso (sem apagar).
- **Backup Android**: `res/xml/invtec_backup_rules.xml` e `invtec_data_extraction_rules.xml` excluem `inventario_conferencia/` e o `FlutterSecureStorage` (dados cifrados sem a chave seriam inúteis e a chave não deve migrar); nada é apagado.
- Foto posterior ao encerramento vira **evidência posterior** (não conta no resultado). Leitura anulada: foto preservada e sinalizada, fora do caderno.

### 6C.2 — Relatório técnico institucional (a partir do resultado CONGELADO)
- **Migration** `20261124100000_add_inventario_relatorio_dados.sql` (somente leitura): `inventario_relatorio_cabecalho` (jsonb), `inventario_relatorio_itens/leituras/divergencias/movimentacoes/posse` (paginadas por cursor, ≤ 1000). Só para campanha FINALIZADA/APROVADA/DEVOLVIDA (`RESULTADO_NAO_CONGELADO` caso contrário); exigem `inventario.view`, e movimentações/posse também `movimentacao.view`/`patrimonio.view`. Itens vêm de `inventario_resultado_itens` + `inventario_fotografia_itens` (dados cadastrais **à época**, não do `patrimonios` atual).
- **Flutter** (`lib/features/inventario/relatorio/`):
  - `relatorio_pdf.dart` — "Relatório Técnico de Inventário Patrimonial" (A4 paisagem, Roboto/Unicode): capa, sumário com **números reais de página** (duas passagens), 1 identificação/metodologia/limitações, 2 resumo executivo (encontrados = sem + com divergência, **sem dupla contagem**; percentual; reconciliação), 3 patrimônios (tombamentos exatos, zeros preservados), 4 movimentações (SEI, fase anterior/durante/posterior, **operação excepcional** destacada), 5 sessões/leituras, 6 divergências/pendências (jamais "extraviado"), 7 conservação/fotos, 8 escopo/bloqueios/exceções/auditoria, 9 conclusão factual + tabela de responsáveis/aprovação, anexos A–E. Cabeçalho/rodapé com revisão, hash do resultado e "Página X de Y". Tabelas em blocos de 25 linhas (custo linear; 3.000 bens + 4.000 leituras = 253 páginas em ~12 s).
  - `relatorio_exportacao.dart` — caderno de evidências (só fotos **confirmadas**, não posteriores, de leituras não anuladas; imagem indisponível/ilegível declarada), CSV (UTF-8 BOM, `;`, tombamento/série como texto), JSON (com `totais_recalculados_dos_itens` e `reconciliacao`), **pacote de prompt para IA** (versionado `1.0`; proíbe inventar dados e concluir extravio; **o app nunca transmite nada** — copiar/salvar apenas).
  - `relatorio_servico.dart` — geração em **Isolate** (entrada só com dados simples), progresso por etapa, falha com etapa identificada (`FalhaGeracaoRelatorio`), regeneração a partir do mesmo resultado congelado (mesmo conteúdo). Os PDFs carregam a marca ASCII `invtec-resultado:<hash>` em `keywords` (a Edge Function confere os bytes).
  - `reconciliar()` compara os totais dos itens com os indicadores congelados; **inconsistência bloqueia o registro**.

### 6C.3 — Finalização, documentos e aprovação (interface)
- **Migration** `20261125100000_add_inventario_documentos_fluxo.sql`: `inventario_pode_registrar_documento` (autoriza o solicitante, devolve `hash_resultado` do banco), `inventario_documento_caminho` (só com integridade confirmada), bucket privado `inventario-documentos` (200 MB; pdf/json/txt/csv) e **somente SELECT** de `storage.objects` para documentos registrados com integridade confirmada e `inventario.view`. Clientes não enviam/alteram/apagam arquivos definitivos.
- **Edge Function** `supabase/functions/inventario-registrar-documento/index.ts` (**NÃO implantada, NÃO testada em Supabase real**): autentica com o JWT do usuário → recebe os bytes → verifica arquivo real (cabeçalho `%PDF-`, `%%EOF`, marca do resultado; JSON/TXT) → calcula SHA-256 **no backend** → grava com `upsert:false` em caminho endereçado pelo conteúdo → `registrar_documento_inventario` (service_role só aqui) → rebaixa o objeto, recalcula e chama `confirmar_integridade_documento_inventario`. O app **nunca** usa service_role nem envia hash.
- **Telas**: *Resumo → Consolidação, finalização e aprovação* (prontidão: sessões abertas, envios pendentes declarados, divergências não revisadas/em análise, limitações de sincronização; **solicitar consolidação**, **finalizar** normal (confirmação irreversível), **finalizar excepcionalmente** e **reverter** (ADMIN, justificativa ≥ 10)); *Documentos* (gerar com progresso, salvar PDF/CSV/JSON/prompt, copiar prompt, **registrar relatório definitivo** com hash do servidor × hash local, versões com integridade, **aprovar/devolver/submeter revisão**, distinção **versão aprovada vigente × revisão pendente**, download com conferência de SHA-256); *Bloqueios → Exceções administrativas* (ADMIN registra com justificativa/validade; ADMIN/GESTOR auditam usos). Aprovação interna ≠ assinatura eletrônica ≠ homologação externa (aviso em tela e no PDF).
- A exceção ao bloqueio **não** desliga gatilhos: o ADMIN opera pelas telas normais e cada uso é gravado de forma imutável.

### Testes da Fase 6C
PostgreSQL isolado: `inventario_f6c1_test.mjs` 61 PASS, `inventario_f6c2_test.mjs` 41 PASS, `inventario_f6c3_test.mjs` 45 PASS (Storage = fixture). Flutter: ver `docs/inventario-homologacao.md`.

## Pendente (após a 6C)
Implantar/testar a Edge Function e o Storage em Supabase de **homologação**; validação real Flutter ↔ Supabase; câmera/Keystore/Windows em aparelho; desempenho em hardware; assinatura eletrônica formal (fora do escopo); logotipos institucionais (nenhum arquivo autorizado no projeto — só o logotipo do InvTec).

## Integração real — preparação (2026-11-18)
Ver `docs/inventario-homologacao.md` (seções 12–15) e `supabase/manual/inventario_deployment_procedure.md`. Resumo: compatibilidade com o
Supabase atual verificada **em modo leitura**; 11 migrations pendentes (20261117…20261125); scripts manuais de pré/pós-checagem e rollback
(`supabase/manual/inventario_{pre_checks,post_checks,rollback}.sql`); correção de desempenho na finalização (`ANALYZE`); build Windows
bloqueado pela falta do componente ATL do Visual Studio (pendente de decisão).

