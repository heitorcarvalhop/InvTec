import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../auth/presentation/auth_controller.dart';
import '../../../patrimonios/data/patrimonio_repository_supabase.dart';
import '../../data/inventario_repository_supabase.dart';
import '../data/conferencia_cifra.dart';
import '../data/conferencia_store.dart';
import '../domain/conferencia_servico.dart';
import '../domain/evidencia_servico.dart';

/// Pasta raiz PRIVADA do app (sobrescrita nos testes por uma pasta temporária).
final conferenciaRaizProvider = FutureProvider<Directory>((ref) => getApplicationSupportDirectory());

/// Onde ficam as chaves de cifra locais (armazenamento seguro do sistema).
final conferenciaChaveProvider = Provider<ProvedorChaveLocal>((ref) => ProvedorChaveSecureStorage());

/// UM único armazenamento por usuário, COMPARTILHADO entre leituras e fotos
/// (duas instâncias sobre os mesmos arquivos corromperiam o diário).
final conferenciaStoreProvider = FutureProvider.autoDispose<ConferenciaStore?>((ref) async {
  // Dependências lidas ANTES de qualquer `await` e provider mantido vivo: a tela o lê com `ref.read`
  // (sem ouvinte), e um provider autoDispose descartado durante o `await` lançava
  // UnmountedRefException ao chamar `ref.watch` depois dele. Também garante UM único
  // armazenamento por usuário (duas instâncias sobre os mesmos arquivos corromperiam o diário).
  // Troca de usuário/dependência ainda recria o provider (o `watch` abaixo invalida).
  ref.keepAlive();
  final profile = ref.watch(authControllerProvider).value?.profile;
  final chave = ref.watch(conferenciaChaveProvider);
  final raizFuturo = ref.watch(conferenciaRaizProvider.future);
  if (profile == null) return null;
  final raiz = await raizFuturo;
  return ConferenciaStoreArquivo(raiz: raiz, userId: profile.id, chave: chave);
});

/// Serviço de conferência do USUÁRIO ATUAL. Troca de usuário cria outro
/// serviço sobre OUTRA pasta: dados de um usuário nunca ficam visíveis a outro
/// e também nunca são apagados na troca.
final conferenciaServicoProvider = FutureProvider.autoDispose<ConferenciaServico?>((ref) async {
  ref.keepAlive(); // ver conferenciaStoreProvider: dependências antes do await, uma instância por usuário
  final profile = ref.watch(authControllerProvider).value?.profile;
  final repositorio = ref.watch(inventarioRepositoryProvider);
  final storeFuturo = ref.watch(conferenciaStoreProvider.future);
  if (profile == null) return null;
  final store = await storeFuturo;
  if (store == null) return null;
  final servico = ConferenciaServico(
    repositorio: repositorio,
    store: store,
    userId: profile.id,
    userNome: profile.nome,
  );
  ref.onDispose(servico.dispose); // antes de aguardar: nunca usar `ref` depois de um `await`
  await servico.recuperar();
  return servico;
});

/// Leituras pendentes deixadas NESTE aparelho por OUTROS usuários (aviso).
final pendenciasOutrosUsuariosProvider = FutureProvider.autoDispose<int>((ref) async {
  final profile = ref.watch(authControllerProvider).value?.profile;
  if (profile == null) return 0;
  final raiz = await ref.watch(conferenciaRaizProvider.future);
  final todos = await ConferenciaStoreArquivo.pendenciasPorUsuario(raiz);
  final meu = ConferenciaStoreArquivo.chaveUsuario(profile.id);
  return todos.entries.where((e) => e.key != meu).fold<int>(0, (a, e) => a + e.value);
});

/// Informação cadastral de EXIBIÇÃO (não oficial) de um tombamento.
class InfoPatrimonioExibicao {
  const InfoPatrimonioExibicao({this.nome, this.gerencia, this.localizacao});
  final String? nome;
  final String? gerencia;
  final String? localizacao;
}

/// Consulta o cadastro pelo tombamento ATUAL EXATO (zeros preservados). Sem
/// associação por tombamento histórico. Qualquer falha/ambiguidade → `null`.
typedef ConsultaPatrimonio = Future<InfoPatrimonioExibicao?> Function(String tombamento);

final consultaPatrimonioProvider = Provider<ConsultaPatrimonio>((ref) {
  final repo = ref.watch(patrimonioRepositoryProvider);
  return (tombamento) async {
    try {
      final r = await repo.buscarPorTombamentoAtualExato(tombamento).timeout(const Duration(seconds: 4));
      if (r.length != 1) return null; // não identificado/ambíguo: o servidor decide
      final d = r.single;
      return InfoPatrimonioExibicao(
        nome: d.patrimonio.descricao ?? d.tipoNome,
        gerencia: d.setorExibidoCompacto,
        localizacao: d.localizacaoNome,
      );
    } catch (_) {
      return null;
    }
  };
});

/// Salva um arquivo exportado. Retorna `false` se o usuário cancelou.
typedef SalvarArquivo = Future<bool> Function(String nome, Uint8List bytes, String mime);

final salvarArquivoProvider = Provider<SalvarArquivo>((ref) {
  return (nome, bytes, mime) async {
    final uri = await FilePicker.saveFile(fileName: nome, bytes: bytes, mimeType: mime);
    return uri != null;
  };
});

/// Fotografias do usuário atual (mesmo armazenamento cifrado das leituras).
final evidenciaServicoProvider = FutureProvider.autoDispose<EvidenciaServico?>((ref) async {
  // Mesmo padrão do conferenciaServicoProvider: vivo (a tela da sessão o lê com `ref.read`), dependências lidas
  // ANTES de qualquer `await` e `onDispose` registrado ANTES de aguardar (não se usa `ref` depois de um `await`).
  ref.keepAlive();
  final profile = ref.watch(authControllerProvider).value?.profile;
  final repositorio = ref.watch(inventarioRepositoryProvider);
  final storeFuturo = ref.watch(conferenciaStoreProvider.future);
  if (profile == null) return null;
  final store = await storeFuturo;
  if (store == null) return null;
  final s = EvidenciaServico(repositorio: repositorio, store: store, userId: profile.id);
  ref.onDispose(s.dispose);
  await s.recuperar();
  return s;
});

/// Origem das imagens. A foto da câmera NUNCA vai para a galeria pública: o
/// arquivo temporário do seletor é lido para a memória, cifrado e apagado.
abstract class SeletorImagem {
  bool get temCamera;
  Future<Uint8List?> capturar();
  Future<Uint8List?> escolherArquivo();
}

class SeletorImagemReal implements SeletorImagem {
  @override
  bool get temCamera => Platform.isAndroid;

  @override
  Future<Uint8List?> capturar() async {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 2400, imageQuality: 90);
    if (x == null) return null;
    final bytes = await x.readAsBytes();
    try {
      final f = File(x.path);
      if (await f.exists()) await f.delete(); // não deixa cópia solta no cache
    } catch (_) {}
    return bytes;
  }

  @override
  Future<Uint8List?> escolherArquivo() async {
    final r = await FilePicker.pickFiles(type: FileType.image);
    if (r.isEmpty) return null;
    return r.first.readAsBytes();
  }
}

final seletorImagemProvider = Provider<SeletorImagem>((ref) => SeletorImagemReal());
