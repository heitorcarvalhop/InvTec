// Utilitários de TESTE para a assinatura dos documentos oficiais (RSASSA-PKCS1-v1_5/SHA-256) — só para o PostgreSQL local descartável.
//
// Fornece: geração de par RSA-2048 (WebCrypto do Node), cadastro da chave PÚBLICA como DONO do banco (único caminho que existe: a
// tabela private.inventario_chaves_assinatura não é acessível a service_role/authenticated/anon), construtor de mensagem
// INDEPENDENTE (não usa assinatura.ts nem o SQL) e `args11`, que converte os 9 argumentos antigos de
// registrar_documento_oficial_inventario nos 11 atuais (kid + assinatura), assinando exatamente o que o BANCO vai remontar.
// A chave privada fica só na memória do processo de teste (nunca gravada em disco nem no banco).
import crypto from 'node:crypto';

const { subtle } = crypto.webcrypto;
const ALG = { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' };

export async function gerarPar() {
  const par = await subtle.generateKey({ ...ALG, modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]) }, true, ['sign', 'verify']);
  const jwk = await subtle.exportKey('jwk', par.publicKey);
  const pkcs8 = Buffer.from(await subtle.exportKey('pkcs8', par.privateKey));
  return {
    privateKey: par.privateKey, publicKey: par.publicKey, jwk,
    pkcs8B64: pkcs8.toString('base64'),
    n: BigInt('0x' + Buffer.from(jwk.n, 'base64url').toString('hex')).toString(),
    e: BigInt('0x' + Buffer.from(jwk.e, 'base64url').toString('hex')).toString(),
  };
}

/** cadastra a chave PÚBLICA (como dono do banco) */
export async function inserirChave(q, kid, par, descricao = 'chave de teste') {
  await q(`insert into private.inventario_chaves_assinatura(kid, modulo, expoente, descricao) values ($1, $2::numeric, $3::numeric, $4)`, [kid, par.n, par.e, descricao]);
}

/** mensagem canônica invtec-doc-sig/v1, montada INDEPENDENTEMENTE do SQL e do assinatura.ts */
export function mensagem(c) {
  return Buffer.from('invtec-doc-sig/v1\n'
    + `inventario_id=${c.inventarioId}\n` + `tipo=${c.tipo}\n` + `revisao=${c.revisao}\n` + `dossie_sha256=${c.dossieSha256}\n`
    + `resultado_hash=${c.resultadoHash}\n` + `texto_sha256=${c.textoSha256}\n` + `documento_sha256=${c.documentoSha256}\n`
    + `tamanho_bytes=${c.tamanhoBytes}\n` + `storage_path=${c.storagePath}\n` + `gerador=${c.gerador}\n` + `kid=${c.kid}\n`, 'utf8');
}

export async function assinarHex(par, msg) {
  return Buffer.from(await subtle.sign(ALG.name, par.privateKey, msg)).toString('hex');
}

export const ZEROS = '0'.repeat(512);

/** sha-256 (hex) do texto canônico que o BANCO produz para o documento (como dono; null se indisponível) */
export async function textoSha(q, inv, tipo, rev, gerador) {
  try {
    const t = tipo === 'EXPORTACAO_DADOS'
      ? (await q(`select private.inventario_documento_json_texto($1,$2) t`, [inv, rev])).rows[0].t
      : (await q(`select private.inventario_documento_texto($1,$2,$3,$4) t`, [inv, tipo, rev, String(gerador).split(':')[2]])).rows[0].t;
    return t == null ? null : crypto.createHash('sha256').update(Buffer.from(t, 'utf8')).digest('hex');
  } catch { return null; }
}

/**
 * [inv, tipo, path, tamanho, sha, resultadoHash, dossieSha, revisao, gerador] -> os mesmos 9 + kid + assinatura.
 * Assina com a chave de teste a mensagem que o banco remontará. Se o estado não permitir montá-la (texto indisponível,
 * campos fora do formato), usa uma assinatura nula (o teste que depende disso falha antes, em outra verificação do banco).
 */
export async function args11(q, par, kid, a9, { adulterar = null } = {}) {
  const [inv, tipo, path, tam, sha, res, dos, rev, ger] = a9;
  const ts = await textoSha(q, inv, tipo, rev, ger);
  let assinatura = ZEROS;
  try {
    if (ts) {
      const m = mensagem({ inventarioId: inv, tipo, revisao: rev, dossieSha256: dos, resultadoHash: res, textoSha256: ts, documentoSha256: sha, tamanhoBytes: tam, storagePath: path, gerador: ger, kid });
      assinatura = await assinarHex(par, adulterar ? adulterar(m) : m);
    }
  } catch { /* mantém a assinatura nula */ }
  return [...a9, kid, assinatura];
}

/** gera o par, cadastra a chave pública e devolve um "assinador" para as suítes (kid padrão: edge-teste-1) */
export async function prepararAssinatura(q, kid = 'edge-teste-1') {
  const par = await gerarPar();
  await inserirChave(q, kid, par);
  return { par, kid, args11: (a9, o) => args11(q, par, kid, a9, o) };
}
