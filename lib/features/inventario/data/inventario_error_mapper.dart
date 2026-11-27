import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

const mensagemSemConexaoInventario =
    'Não foi possível conectar. Verifique sua conexão e tente novamente.';

const _generica =
    'Não foi possível concluir a operação. Tente novamente em alguns instantes.';

/// Códigos cujas mensagens as RPCs do inventário escrevem em PT-BR, prontas
/// para o usuário (42501 permissão, 55000 estado inválido, 22023 dado
/// inválido, 23P01 campanha conflitante, 23505 duplicidade, P0002 inexistente,
/// 55006 bloqueio de movimentação).
const _codigosComMensagemPronta = {
  '42501', '55000', '22023', '23P01', '23505', 'P0002', '55006',
};

/// Mensagens dedicadas para as DICAS (`hint`) conhecidas do servidor.
const _porHint = {
  'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL':
      'Políticas que exigem fotografias ainda não estão disponíveis: o '
      'armazenamento de evidências fotográficas não foi implantado.',
  'RESULTADO_CONGELADO':
      'Os resultados desta campanha estão congelados. Registre uma correção posterior.',
  'INVENTARIO_SUSPENSO': 'A campanha está suspensa.',
  'INTEGRIDADE_RESULTADO_COMPROMETIDA':
      'Operação recusada pelo servidor: o resultado congelado desta campanha NÃO confere com o hash '
      'gravado (possível adulteração ou erro grave). Não há registro de relatório definitivo, aprovação '
      'nem devolução até a administração do banco investigar. Nada foi alterado.',
  'INTEGRIDADE_INDISPONIVEL':
      'Operação recusada pelo servidor: não foi possível verificar a integridade do resultado '
      'congelado agora. Isso NÃO significa que o resultado esteja íntegro. Tente novamente; se '
      'persistir, acione a administração do banco. Nada foi alterado.',
  'RESULTADO_IMUTAVEL': 'O resultado congelado é imutável e não pode ser alterado.',
  'RESULTADO_INCONSISTENTE': 'O resultado não pôde ser criado: seus dados não conferem com os itens gravados.',
};

/// Mensagem dedicada para uma DICA (`hint`/`codigo`) conhecida, ou `null`. Usada também para o `codigo`
/// devolvido pela Edge Function de registro de documentos (ela repassa o hint da RPC).
String? mensagemInventarioPorHint(Object? hint) => hint is String ? _porHint[hint] : null;

/// Mensagem segura (PT-BR) para qualquer erro do módulo. Nunca repassa
/// SQLSTATE, nome de constraint ou stack trace.
String mapInventarioErrorMessage(Object error) {
  if (error is SocketException) return mensagemSemConexaoInventario;
  if (error is PostgrestException) {
    final hint = error.hint;
    if (hint != null && _porHint.containsKey(hint)) return _porHint[hint]!;
    final codigo = error.code;
    if (codigo != null && _codigosComMensagemPronta.contains(codigo)) {
      final m = error.message.trim();
      if (m.isNotEmpty && !_pareceCru(m)) return m;
      if (codigo == '42501') {
        return 'Você não possui permissão para esta operação.';
      }
    }
    // Falhas de transporte do PostgREST costumam vir sem código.
    final txt = error.message.toLowerCase();
    if (txt.contains('socket') || txt.contains('connection') || txt.contains('timeout')) {
      return mensagemSemConexaoInventario;
    }
    return _generica;
  }
  final txt = error.toString().toLowerCase();
  if (txt.contains('socketexception') ||
      txt.contains('clientexception') ||
      txt.contains('failed host lookup') ||
      txt.contains('connection')) {
    return mensagemSemConexaoInventario;
  }
  return _generica;
}

bool _pareceCru(String m) => [
  RegExp(r'^[0-9A-Z]{5}$'),
  RegExp(r'relation ".*" does not exist'),
  RegExp(r'constraint ".*"'),
  RegExp(r'at character \d+'),
  RegExp(r'violates'),
].any((p) => p.hasMatch(m));
