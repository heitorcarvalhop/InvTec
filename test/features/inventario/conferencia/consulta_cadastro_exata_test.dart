import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_providers.dart';
import 'package:invtec/features/patrimonios/data/patrimonio_repository_supabase.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart';

import '../../patrimonios/fake_patrimonio_repository.dart';

/// A busca do cadastro trata zeros à esquerda como equivalentes (o fake reproduz o regex `^0*N$` do servidor),
/// mas o servidor da CONFERÊNCIA compara o texto exato: a verificação não pode "encontrar" outro identificador.
void main() {
  PatrimonioDetalhe bem(String numero) => PatrimonioDetalhe(
    patrimonio: Patrimonio(
      id: 'p-$numero', numeroPatrimonio: numero, tipoId: 't', status: PatrimonioStatus.emUso, setorAtualId: 's',
      dataCadastro: DateTime.utc(2026), atualizadoEm: DateTime.utc(2026),
    ),
    tipoNome: 'Notebook',
    setorNome: 'GETEC',
  );

  Future<VerificacaoCadastro> consultar(String lido) async {
    final c = ProviderContainer(overrides: [
      patrimonioRepositoryProvider.overrideWithValue(FakePatrimonioRepository(itens: [bem('3607097')])),
    ]);
    addTearDown(c.dispose);
    return (await c.read(consultaPatrimonioProvider)(lido)).verificacao;
  }

  test('o mesmo identificador (ignorando espaços e caixa) é encontrado', () async {
    expect(await consultar('3607097'), VerificacaoCadastro.encontrado);
    expect(await consultar(' 3607097 '), VerificacaoCadastro.encontrado);
  });

  test('com zeros à esquerda NÃO é o mesmo bem: não localizado (nunca confirma 3607097)', () async {
    expect(await consultar('03607097'), VerificacaoCadastro.naoLocalizado);
  });

  test('outro número: não localizado', () async {
    expect(await consultar('3607079'), VerificacaoCadastro.naoLocalizado);
  });
}
