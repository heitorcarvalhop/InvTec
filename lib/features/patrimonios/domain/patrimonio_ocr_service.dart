import 'dart:typed_data';
import 'dart:ui';

import 'tombamento_normalizacao.dart';

/// Abstração do reconhecimento de texto (OCR) usado pelo scanner
/// patrimonial — nunca importa `google_mlkit_*` aqui (ver
/// `PatrimonioOcrServiceMlkit` em `lib/features/patrimonios/data/` para a
/// implementação concreta), para que `ScannerLeituraOrquestrador` e os
/// testes de domínio nunca dependam de um plugin de plataforma.
abstract class PatrimonioOcrService {
  /// Reconhece texto dentro de [areaLeituraRelativa] em [imagemPng].
  ///
  /// [imagemPng] são os bytes PNG de um SNAPSHOT do preview da câmera,
  /// produzido pela UI via `RepaintBoundary.toImage()` — NUNCA vem de
  /// `BarcodeCapture.image` do `mobile_scanner`: esse campo só é
  /// preenchido quando pelo menos um código de barras já foi decodificado
  /// naquele frame, o que tornaria o OCR inútil justamente no caso em que
  /// ele é necessário (etiqueta com código de barras ilegível/danificado).
  ///
  /// [larguraPx]/[alturaPx] são as dimensões reais de [imagemPng].
  ///
  /// [areaLeituraRelativa] é o retângulo da área central de leitura em
  /// coordenadas RELATIVAS 0..1 (mesma convenção 0..1 de
  /// `MobileScannerController.setFocusPoint`) — só textos cuja caixa
  /// delimitadora esteja majoritariamente dentro desta área contam; texto
  /// fora (outra etiqueta visível, número de série, data impressa etc.) é
  /// descartado como ruído.
  ///
  /// Devolve candidatos BRUTOS plausíveis (ver
  /// [ocrTextoPareceCandidatoTombamentoPlausivel]) — SEM nenhuma correção
  /// de caractere, e NUNCA escolhendo um único valor quando mais de um
  /// candidato plausível aparece no mesmo quadro (lista com 2+ itens é
  /// exatamente esse caso — quem chama, nunca este método, decide o que
  /// fazer com a ambiguidade). Lista vazia = nenhum texto plausível dentro
  /// da área de leitura neste quadro.
  Future<List<String>> reconhecerCandidatosTombamento({
    required Uint8List imagemPng,
    required int larguraPx,
    required int alturaPx,
    required Rect areaLeituraRelativa,
  });

  /// Libera recursos nativos (ex.: fecha o `TextRecognizer` do ML Kit) —
  /// chamado uma única vez quando o serviço não for mais usado (ver
  /// `ScannerLeituraOrquestrador.dispose`). Idempotente.
  Future<void> dispose();
}

/// Converte [areaRelativa] (coordenadas 0..1, mesma convenção de
/// `MobileScannerController.setFocusPoint`) para pixels de uma imagem
/// [larguraPx] x [alturaPx] — função pura, usada por
/// `PatrimonioOcrServiceMlkit` e direto testável sem nenhum plugin.
Rect ocrAreaLeituraRelativaParaPixels(
  Rect areaRelativa, {
  required int larguraPx,
  required int alturaPx,
}) {
  return Rect.fromLTRB(
    areaRelativa.left * larguraPx,
    areaRelativa.top * alturaPx,
    areaRelativa.right * larguraPx,
    areaRelativa.bottom * alturaPx,
  );
}

/// `true` quando [caixa] está "majoritariamente dentro" de [areaPx] — a
/// fração da ÁREA de [caixa] que se sobrepõe a [areaPx] é >= [fracaoMinima]
/// (padrão 50%). [caixa] e [areaPx] devem estar na MESMA unidade (pixels da
/// imagem processada) — nunca misturar com coordenadas relativas 0..1
/// (ver [ocrAreaLeituraRelativaParaPixels]).
bool ocrCaixaEstaDentroDaArea(
  Rect caixa,
  Rect areaPx, {
  double fracaoMinima = 0.5,
}) {
  final overlapLeft = caixa.left > areaPx.left ? caixa.left : areaPx.left;
  final overlapTop = caixa.top > areaPx.top ? caixa.top : areaPx.top;
  final overlapRight = caixa.right < areaPx.right ? caixa.right : areaPx.right;
  final overlapBottom = caixa.bottom < areaPx.bottom
      ? caixa.bottom
      : areaPx.bottom;
  final overlapWidth = overlapRight - overlapLeft;
  final overlapHeight = overlapBottom - overlapTop;
  if (overlapWidth <= 0 || overlapHeight <= 0) return false;

  final areaCaixa = caixa.width * caixa.height;
  if (areaCaixa <= 0) return false;

  final areaOverlap = overlapWidth * overlapHeight;
  return (areaOverlap / areaCaixa) >= fracaoMinima;
}

final RegExp _ocrContemEspaco = RegExp(r'\s');
final RegExp _ocrPareceData = RegExp(r'^\d{1,4}[/-]\d{1,2}[/-]\d{1,4}$');
final RegExp _ocrPareceNumeroDecimal = RegExp(r'^\d+([.,]\d+)+$');

/// `true` quando [textoBruto] PARECE um tombamento — filtra só ruído ÓBVIO
/// do OCR, nunca inventa um formato "oficial" de tombamento (tombamentos
/// podem ser puramente numéricos, de qualquer tamanho, OU alfanuméricos
/// livres — ex. legado `"TI-769"` — regra confirmada do projeto, ver
/// `tombamento_normalizacao.dart`):
/// - vazio: nunca plausível.
/// - contém espaço (múltiplas palavras): descrição, nunca um tombamento.
/// - parece uma data (`dd/mm/aaaa`, `dd-mm-aaaa`, `aaaa-mm-dd` etc.): outro
///   campo da etiqueta, nunca o tombamento.
/// - parece um número com separador decimal/milhar (`,`/`.`, ex.
///   `"12,34"`, `"1.234,56"`): outro campo, nunca o tombamento (nenhum
///   tombamento do projeto usa vírgula/ponto).
/// - sem NENHUM dígito (palavra só de letras, ex. `"SEMAD"`): cabeçalho/
///   descrição, nunca um tombamento — alfanuméricos legítimos (`"TI-769"`)
///   têm dígito e continuam aceitos.
/// - depois disso, só precisa ser [TombamentoTipo.numerico] ou
///   [TombamentoTipo.naoNumerico] pela MESMA regra usada em todo o projeto
///   (nunca [TombamentoTipo.vazio]/[TombamentoTipo.somenteZeros]).
///
/// NUNCA tenta "corrigir" o texto (ex.: trocar O por 0) — só classifica
/// como plausível ou não; a decisão de qual candidato usar quando houver
/// mais de um plausível no mesmo quadro é de
/// `ScannerEstabilizadorLeitura`, nunca desta função.
bool ocrTextoPareceCandidatoTombamentoPlausivel(String textoBruto) {
  if (textoBruto.isEmpty) return false;
  if (!_ocrTemDigito.hasMatch(textoBruto)) return false;
  if (ocrEhTermoInstitucional(textoBruto)) return false;
  if (_ocrContemEspaco.hasMatch(textoBruto)) return false;
  if (_ocrPareceData.hasMatch(textoBruto)) return false;
  if (_ocrPareceNumeroDecimal.hasMatch(textoBruto)) return false;
  final tipo = normalizarTombamentoParaComparacao(textoBruto).tipo;
  return tipo == TombamentoTipo.numerico || tipo == TombamentoTipo.naoNumerico;
}

/// Termos de cabeçalho/rodapé institucional das etiquetas (comparados sem
/// acento e sem diferença de maiúsculas/minúsculas, ver
/// [ocrSemAcentoEmMinusculas]) — NUNCA são tombamento nem descrição útil.
/// Mantida como constante pública para ser testável e ajustável num único
/// lugar.
const Set<String> ocrTermosInstitucionais = {
  'semad',
  'secretaria',
  'estado',
  'governo',
  'goias',
  'de',
  'do',
  'da',
  'patrimonio',
  'patrimonial',
  'tombamento',
  'tombo',
  'numero',
  'num',
  'no',
  'n',
};

const Map<String, String> _ocrSemAcentoMapa = {
  'á': 'a',
  'à': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'é': 'e',
  'è': 'e',
  'ê': 'e',
  'ë': 'e',
  'í': 'i',
  'ì': 'i',
  'î': 'i',
  'ï': 'i',
  'ó': 'o',
  'ò': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ú': 'u',
  'ù': 'u',
  'û': 'u',
  'ü': 'u',
  'ç': 'c',
};

/// Minúsculas e sem acentos — base da comparação com
/// [ocrTermosInstitucionais].
String ocrSemAcentoEmMinusculas(String texto) {
  final buffer = StringBuffer();
  for (final c in texto.toLowerCase().split('')) {
    buffer.write(_ocrSemAcentoMapa[c] ?? c);
  }
  return buffer.toString();
}

final RegExp _ocrSeparadoresDeBorda = RegExp(r'^[^A-Za-z0-9]+|[^A-Za-z0-9]+$');
final RegExp _ocrTemDigito = RegExp(r'\d');
final RegExp _ocrSomenteSimbolos = RegExp(r'^[^A-Za-z0-9]+$');

/// `true` quando [palavra] é um termo institucional (ver
/// [ocrTermosInstitucionais]) — ignora acento, caixa e pontuação nas bordas
/// (`"Goiás:"`, `"N°"`).
bool ocrEhTermoInstitucional(String palavra) {
  final limpa = ocrSemAcentoEmMinusculas(
    palavra.replaceAll(_ocrSeparadoresDeBorda, ''),
  );
  return limpa.isEmpty || ocrTermosInstitucionais.contains(limpa);
}

/// Extrai de UMA linha de OCR os candidatos a tombamento. Regras:
/// - palavras institucionais ([ocrTermosInstitucionais]) e símbolos soltos
///   são descartados (ex. `"SEMAD"`, `"Estado de Goiás"`);
/// - sobrando UMA única palavra e ela PARECE um tombamento
///   ([ocrTextoPareceCandidatoTombamentoPlausivel]: tem ao menos um dígito),
///   essa é o candidato — vale para `"03637097"` e também `"SEMAD 03637097"`
///   (cabeçalho e número na mesma linha);
/// - sobrando mais de uma palavra, a linha é uma descrição (`"Mesa 2
///   gavetas"`) e não gera candidato;
/// - uma palavra só de letras NUNCA é tombamento.
List<String> ocrExtrairCandidatosTombamentoDaLinha(String linha) {
  final palavras = linha
      .trim()
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty && !_ocrSomenteSimbolos.hasMatch(p))
      .where((p) => !ocrEhTermoInstitucional(p))
      .map((p) => p.replaceAll(_ocrSeparadoresDeBorda, ''))
      .where((p) => p.isNotEmpty)
      .toList();
  if (palavras.length != 1) return const [];
  final unica = palavras.single;
  return ocrTextoPareceCandidatoTombamentoPlausivel(unica) ? [unica] : const [];
}
