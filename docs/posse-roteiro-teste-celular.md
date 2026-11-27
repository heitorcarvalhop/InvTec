# Roteiro de teste no celular — Controle de Posse (APK 1.5.0+17 de teste)

**Pré-requisitos:** migration `20261116100000` aplicada em produção; patrimônio de
teste **escolhido e autorizado por você** (o histórico é imutável — o teste vira
registro permanente; use um equipamento descartável/de teste).

APK: `C:\Users\heitor.pereira\BackupsPrivados\APK-TESTE-1.5.0+17-POSSE\InvTec-1.5.0+17-TESTE-POSSE-arm64-v8a.apk`
(versionCode 2017 > 2016, mesma assinatura e applicationId `com.invtec.invtec`).

1. Instalar o APK **sobre** o 1.5.0+16 (sem desinstalar). Conferir que o login continua válido e que Scanner, listagem e movimentações abrem.
2. Entrar com ADMIN/GESTOR/OPERADOR → abrir os detalhes do patrimônio de teste. Anotar gerência, localização e situação.
3. Ver o card **Posse do equipamento** = "Posse não informada".
4. **Atribuir posse** → informar o nome de teste → Confirmar. Ver o diálogo de confirmação e a mensagem de sucesso.
5. Expandir **Histórico de posse**: 1 evento "Atribuição", data/hora local correta.
6. **Alterar posse** → outro nome → confirmar. Histórico: 2 eventos (Alteração).
7. **Retirar posse** → confirmar. Card volta a "Posse não informada"; histórico: 3 eventos (Remoção).
8. Reabrir o patrimônio (e fechar/abrir o app): os 3 eventos permanecem.
9. Conferir que gerência, localização e situação são as anotadas no passo 2 e que **nenhuma movimentação** nova apareceu.
10. Entrar com **CONSULTA** → abrir o mesmo patrimônio: card e histórico visíveis, **sem** botões de alterar. (Não tentar alterar.)

Verificação no banco (somente leitura, depois do teste): `select * from patrimonio_historico_posse order by realizado_em;` deve ter exatamente 3 linhas; `posse_atual_nome` do patrimônio = NULL.
