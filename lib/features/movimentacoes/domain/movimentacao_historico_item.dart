import '../../../core/utils/setor_display.dart';
import 'movimentacao.dart';

/// Entrada do histórico (timeline) de UM patrimônio, com os nomes de
/// setor/localização de origem e destino já resolvidos (via embed do
/// Postgrest) para exibição — a mesma ideia de [MovimentacaoResumo], só que
/// com todos os campos que a tela de detalhe do patrimônio precisa exibir.
/// Assim como [Movimentacao], é imutável: o histórico nunca é editado
/// (ver docs/database.md, seção "Histórico imutável").
class MovimentacaoHistoricoItem {
  const MovimentacaoHistoricoItem({
    required this.id,
    required this.tipo,
    this.setorOrigemNome,
    this.setorDestinoNome,
    this.setorOrigemSigla,
    this.setorDestinoSigla,
    this.localizacaoOrigemNome,
    this.localizacaoDestinoNome,
    this.localizacaoOrigemUnidade,
    this.localizacaoDestinoUnidade,
    this.responsavelOrigem,
    this.responsavelDestino,
    this.motivo,
    this.observacao,
    required this.dataMovimentacao,
  });

  factory MovimentacaoHistoricoItem.fromJson(Map<String, dynamic> json) {
    final setorOrigem = json['setor_origem'] as Map<String, dynamic>?;
    final setorDestino = json['setor_destino'] as Map<String, dynamic>?;
    final localizacaoOrigem = json['localizacao_origem'] as Map<String, dynamic>?;
    final localizacaoDestino = json['localizacao_destino'] as Map<String, dynamic>?;

    return MovimentacaoHistoricoItem(
      id: json['id'] as String,
      tipo: MovimentacaoTipo.fromValue(json['tipo'] as String),
      setorOrigemNome: setorOrigem?['nome'] as String?,
      setorDestinoNome: setorDestino?['nome'] as String?,
      setorOrigemSigla: setorOrigem?['sigla'] as String?,
      setorDestinoSigla: setorDestino?['sigla'] as String?,
      localizacaoOrigemNome: localizacaoOrigem?['nome'] as String?,
      localizacaoDestinoNome: localizacaoDestino?['nome'] as String?,
      // Gerência dona de cada localização (embed aninhado `setores(nome, sigla)`).
      localizacaoOrigemUnidade: gerenciaDaLocalizacao(localizacaoOrigem),
      localizacaoDestinoUnidade: gerenciaDaLocalizacao(localizacaoDestino),
      responsavelOrigem: json['responsavel_origem'] as String?,
      responsavelDestino: json['responsavel_destino'] as String?,
      motivo: json['motivo'] as String?,
      observacao: json['observacao'] as String?,
      dataMovimentacao: DateTime.parse(json['data_movimentacao'] as String),
    );
  }

  final String id;
  final MovimentacaoTipo tipo;
  final String? setorOrigemNome;
  final String? setorDestinoNome;
  final String? setorOrigemSigla;
  final String? setorDestinoSigla;
  final String? localizacaoOrigemNome;
  final String? localizacaoDestinoNome;

  /// Sigla (ou nome) da gerência dona de cada localização. `null` quando o
  /// dado não veio — o rótulo cai para só o nome, nunca bloqueia a tela.
  final String? localizacaoOrigemUnidade;
  final String? localizacaoDestinoUnidade;
  final String? responsavelOrigem;
  final String? responsavelDestino;
  final String? motivo;
  final String? observacao;
  final DateTime dataMovimentacao;

  /// "NOME · GERÊNCIA" (ver [rotuloLocalComGerencia]): o mesmo nome de local existe
  /// em gerências diferentes, então só o nome não identifica o local.
  String? get localizacaoOrigemRotulo =>
      rotuloLocalComGerencia(nome: localizacaoOrigemNome, gerencia: localizacaoOrigemUnidade);
  String? get localizacaoDestinoRotulo =>
      rotuloLocalComGerencia(nome: localizacaoDestinoNome, gerencia: localizacaoDestinoUnidade);

  /// texto COMPACTO de origem/destino: a sigla real do
  /// setor quando cadastrada, senão o nome completo. [setorOrigemNome]/
  /// [setorDestinoNome] continuam disponíveis para tooltip/detalhamento.
  String? get setorOrigemExibidoCompacto => siglaOuNomeSetor(sigla: setorOrigemSigla, nome: setorOrigemNome);
  String? get setorDestinoExibidoCompacto => siglaOuNomeSetor(sigla: setorDestinoSigla, nome: setorDestinoNome);
}
