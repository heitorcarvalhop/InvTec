/// Regras do nome do possuidor — ESPELHAM `private.normalizar_nome_posse` e
/// as validações de `public.alterar_posse_patrimonio` (migration
/// `20261116100000_add_posse_patrimonio.sql`). O servidor é sempre a
/// autoridade; isto só dá feedback imediato.
const int posseNomeMaxLength = 150;

final RegExp _espacos = RegExp(r'[\s ]+');
final RegExp _controle = RegExp(r'[\u0000-\u001f\u007f]');
// ao menos um caractere que não seja espaço, pontuação ASCII ou dígito.
final RegExp _temLetra = RegExp(r'[^\s \d!-/:-@\[-`{-~]');

/// trim + colapsa qualquer sequência de espaços em um só; em branco → `null`.
/// Preserva caixa, acentos, hífens e apóstrofos.
String? normalizarNomePosse(String? valor) {
  if (valor == null) return null;
  final n = valor.replaceAll(_espacos, ' ').trim();
  return n.isEmpty ? null : n;
}

/// Valida [valor] (já bruto do campo). Devolve a mensagem de erro ou `null`.
/// Campo vazio é erro AQUI: remover a posse é uma ação explícita separada
/// ("Retirar posse"), nunca um campo em branco salvo por engano.
String? validarNomePosse(String? valor) {
  final n = normalizarNomePosse(valor);
  if (n == null) return 'Informe o nome do possuidor.';
  if (n.length > posseNomeMaxLength) {
    return 'O nome pode ter no máximo $posseNomeMaxLength caracteres.';
  }
  if (_controle.hasMatch(n)) return 'O nome contém caracteres inválidos.';
  if (!_temLetra.hasMatch(n)) return 'O nome deve conter letras.';
  return null;
}
