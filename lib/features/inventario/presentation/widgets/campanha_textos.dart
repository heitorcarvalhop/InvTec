import '../../domain/inventario.dart';

/// Textos da conferência por estado da campanha. Só descrevem as regras que o
/// servidor já aplica (nova sessão só em EM_ANDAMENTO; envio recusado em
/// SUSPENSO); nada aqui decide ou libera uma operação.

/// Explicação do cartão "Conferência patrimonial" do Resumo.
String textoCartaoConferencia(String status) => switch (status) {
  InventarioStatus.emAndamento =>
    'Abra uma sessão para conferir bens por leitura de etiqueta ou digitação, com envio automático ou reservado. '
        'Sessões já abertas neste aparelho continuam funcionando offline.',
  InventarioStatus.suspenso =>
    'Campanha suspensa: não é possível abrir novas sessões. As leituras já registradas neste aparelho são '
        'preservadas, mas o envio ao servidor fica bloqueado até a retomada da campanha. '
        'Depois da retomada, a sincronização é restabelecida e as leituras podem ser enviadas.',
  _ =>
    'A campanha não está em andamento: novas sessões não são abertas, mas sessões já abertas neste aparelho '
        'ainda podem enviar leituras (leituras tardias viram evidência posterior quando a campanha já foi encerrada).',
};

/// Rótulo do botão do cartão. Suspensa: não oferece "abrir/retomar sessão"
/// (que sugere trabalho novo), só a consulta/recuperação dos dados locais.
String rotuloBotaoConferencia(String status) =>
    status == InventarioStatus.suspenso ? 'Consultar leituras locais' : 'Conferir / retomar sessão';

/// Aviso da tela de conferência quando a campanha não aceita nova sessão.
String avisoCampanhaSemNovaSessao(String status) {
  final rotulo = InventarioStatus.rotulo(status);
  if (status == InventarioStatus.suspenso) {
    return 'A campanha está "$rotulo": não aceita novas sessões. As leituras já registradas neste aparelho '
        'são preservadas e podem ser consultadas, mas o envio ao servidor fica bloqueado até a retomada da '
        'campanha. Depois da retomada, a sincronização é restabelecida.';
  }
  return 'A campanha está "$rotulo": não aceita novas sessões. '
      'Sessões já abertas neste aparelho continuam disponíveis para envio.';
}

/// Consequências exibidas no diálogo de suspensão.
const consequenciasSuspensao =
    'Enquanto suspensa: novas sessões não podem ser abertas e o envio de leituras ao servidor é recusado. '
    'As leituras locais são preservadas nos aparelhos e só poderão ser enviadas depois da retomada. '
    'Dados e sessões são preservados. '
    'Atenção: suspender a campanha NÃO suspende o bloqueio de movimentações.';

/// Consequências exibidas no diálogo de retomada.
const consequenciasRetomada =
    'A campanha volta a aceitar novas sessões e leituras, e os aparelhos podem sincronizar '
    'as leituras que ficaram guardadas durante a suspensão.';

/// Mensagem quando o envio é recusado por suspensão (sessão e lista de leituras).
const mensagemEnvioBloqueadoPorSuspensao =
    'Campanha suspensa: as leituras foram mantidas neste aparelho. O envio ao servidor fica bloqueado '
    'até a retomada da campanha; depois dela, a sincronização é restabelecida.';
