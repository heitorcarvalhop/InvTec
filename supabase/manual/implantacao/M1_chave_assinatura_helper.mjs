// InvTec — ajudante do procedimento da chave de assinatura (usado por M1_chave_assinatura.ps1). Só módulos nativos do Node.
// NUNCA imprime a chave privada. Lê o arquivo da chave só em memória.
//
//   node M1_chave_assinatura_helper.mjs verificar <arquivo-pkcs8-b64> <modulo-decimal-do-banco> <expoente-do-banco> [kid] [arquivo-sql-teste-banco]
//     1. a chave PRIVADA do arquivo corresponde (mesmo módulo e expoente) à chave PÚBLICA gravada no banco?
//     2. assina uma mensagem de teste (nonce aleatório) e verifica com a chave pública montada a partir dos valores LIDOS DO BANCO;
//     3. uma mensagem alterada precisa ser recusada;
//     4. (opcional) grava um SELECT para o verificador SQL do próprio banco (só material público: mensagem e assinatura de teste).
//   node M1_chave_assinatura_helper.mjs impressao <arquivo-pkcs8-b64>
//     imprime só a impressão digital (SHA-256 do SPKI) e o módulo decimal derivados da chave (material público).
import fs from 'node:fs';
import crypto from 'node:crypto';

const [, , cmd, arq, mod, exp, kid, sqlOut] = process.argv;
const falha = (m) => { console.error(m); process.exit(2); };
if (!cmd || !arq) falha('uso: verificar <arquivo> <modulo> <expoente> [kid] [sql] | impressao <arquivo>');

function carregar(arquivo) {
  const b64 = fs.readFileSync(arquivo, 'utf8').trim();
  if (!/^[A-Za-z0-9+/=]+$/.test(b64) || b64.length < 1000) falha('arquivo da chave fora do formato esperado (PKCS#8 em base64, uma linha)');
  const priv = crypto.createPrivateKey({ key: Buffer.from(b64, 'base64'), format: 'der', type: 'pkcs8' });
  if (priv.asymmetricKeyType !== 'rsa' || priv.asymmetricKeyDetails.modulusLength !== 2048) falha('a chave não é RSA-2048');
  const pub = crypto.createPublicKey(priv);
  const jwk = pub.export({ format: 'jwk' });
  const n = BigInt('0x' + Buffer.from(jwk.n, 'base64url').toString('hex')).toString();
  const e = BigInt('0x' + Buffer.from(jwk.e, 'base64url').toString('hex')).toString();
  const spki = pub.export({ format: 'der', type: 'spki' });
  return { priv, pub, n, e, digital: crypto.createHash('sha256').update(spki).digest('hex') };
}

const k = carregar(arq);
if (cmd === 'impressao') {
  console.log(JSON.stringify({ impressao_digital: k.digital, modulo_decimal: k.n, expoente: k.e }));
  process.exit(0);
}
if (cmd !== 'verificar') falha('comando desconhecido');
if (!/^[0-9]+$/.test(mod ?? '') || !/^[0-9]+$/.test(exp ?? '')) falha('módulo/expoente do banco inválidos');

const correspondeAoBanco = k.n === mod && k.e === exp;
// chave pública reconstruída SÓ com o que o banco guarda
const hex = (d) => { let h = BigInt(d).toString(16); if (h.length % 2) h = '0' + h; return Buffer.from(h, 'hex').toString('base64url'); };
const pubBanco = crypto.createPublicKey({ key: { kty: 'RSA', n: hex(mod), e: hex(exp) }, format: 'jwk' });
const msg = Buffer.from(`invtec-doc-sig/v1\nteste-de-chave=1\nkid=${kid ?? ''}\nnonce=${crypto.randomBytes(16).toString('hex')}\n`, 'utf8');
const sig = crypto.sign('sha256', msg, { key: k.priv, padding: crypto.constants.RSA_PKCS1_PADDING });
const verifica = (m, s) => crypto.verify('sha256', m, { key: pubBanco, padding: crypto.constants.RSA_PKCS1_PADDING }, s);
const adulterada = Buffer.concat([msg, Buffer.from('x')]);
const out = {
  chave_privada_corresponde_a_publica_do_banco: correspondeAoBanco,
  assinatura_verificada_com_a_publica_do_banco: verifica(msg, sig),
  mensagem_alterada_recusada: !verifica(adulterada, sig),
  impressao_digital: k.digital,
};
out.ok = out.chave_privada_corresponde_a_publica_do_banco && out.assinatura_verificada_com_a_publica_do_banco && out.mensagem_alterada_recusada;
if (sqlOut && kid) {
  const q = (b) => `decode('${b.toString('hex')}', 'hex')`;
  fs.writeFileSync(sqlOut, `-- Teste do verificador SQL do banco (SOMENTE SELECT; só material público). Rode no SQL Editor (dono do banco).\n`
    + `-- Esperado: ok_esperado = 'OK' e adulterada_esperado = 'ASSINATURA_INVALIDA'.\n`
    + `select private.inventario_assinatura_verifica('${kid}', ${q(msg)}, ${q(sig)}) as ok_esperado,\n`
    + `       private.inventario_assinatura_verifica('${kid}', ${q(adulterada)}, ${q(sig)}) as adulterada_esperado;\n`, 'utf8');
  out.sql_teste_banco = sqlOut;
}
console.log(JSON.stringify(out));
process.exit(out.ok ? 0 : 1);
