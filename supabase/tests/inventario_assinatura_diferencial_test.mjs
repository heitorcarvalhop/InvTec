// REVISÃO CRIPTOGRÁFICA — teste DIFERENCIAL do verificador RSASSA-PKCS1-v1_5/SHA-256 em PL/pgSQL contra implementações consolidadas
// (OpenSSL via node:crypto e WebCrypto), mais a aritmética de `numeric` do PostgreSQL contra BigInt. PostgreSQL LOCAL DESCARTÁVEL
// (porta 54329, db invtec_test, migrations 20261128100000/20261128110000 aplicadas). NUNCA toca produção.
//   node supabase/tests/inventario_assinatura_diferencial_test.mjs
// Complementa inventario_assinatura_rsa_test.mjs: lá os ataques são dirigidos; aqui o critério é "o SQL decide EXATAMENTE como o OpenSSL" em
// milhares de entradas aleatórias/mutadas (qualquer divergência — para mais ou para menos — é falha).
import pg from 'pg';
import crypto from 'node:crypto';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

const verifica = async (n, e, msg, sig) => (await q('select private.inventario_rsa_sha256_verifica($1::numeric,$2::numeric,$3::bytea,$4::bytea) ok', [n, e, msg, sig])).rows[0].ok;
const big = (buf) => BigInt('0x' + (buf.toString('hex') || '0'));
const b64u = (s) => Buffer.from(s, 'base64url');
const rnd = (n) => crypto.randomBytes(n);
const rint = (n) => crypto.randomInt(n);
function novaChave() {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 2048, publicExponent: 65537 });
  const jp = privateKey.export({ format: 'jwk' });
  const n = big(b64u(jp.n));
  return { privateKey, publicKey, n, nStr: n.toString() };
}
const assina = (k, m) => crypto.sign('sha256', m, { key: k.privateKey, padding: crypto.constants.RSA_PKCS1_PADDING });
const verificaOpenSsl = (k, m, s) => { try { return crypto.verify('sha256', m, { key: k.publicKey, padding: crypto.constants.RSA_PKCS1_PADDING }, s); } catch { return false; } };

// ---- D1 DIFERENCIAL: o SQL e o OpenSSL decidem IGUAL em assinaturas válidas e mutadas (bit, byte, truncada, estendida, trocada, de outra msg/chave)
{
  const chaves = [novaChave(), novaChave(), novaChave()];
  let total = 0, divergencias = [], validas = 0, aceitasMutadas = 0;
  for (let i = 0; i < 400; i++) {
    const k = chaves[i % 3]; const m = rnd(rint(300)); const s = assina(k, m);
    const casos = [['valida', m, s]];
    const flip = Buffer.from(s); flip[rint(256)] ^= 1 << rint(8); casos.push(['bit', m, flip]);
    const byte = Buffer.from(s); const pos = rint(256); byte[pos] ^= 1 + rint(255); casos.push(['byte', m, byte]); // XOR com 1..255: o byte sempre muda
    casos.push(['trunc', m, s.subarray(0, 1 + rint(255))]);
    casos.push(['ext', m, Buffer.concat([s, rnd(1 + rint(4))])]);
    casos.push(['zero-esq', m, Buffer.concat([Buffer.from([0]), s])]);
    casos.push(['outra-msg', Buffer.concat([m, Buffer.from([1])]), s]);
    casos.push(['outra-chave', m, assina(chaves[(i + 1) % 3], m)]);
    casos.push(['aleatoria', m, rnd(256)]);
    for (const [nome, mm, ss] of casos) {
      total++;
      const sql = await verifica(k.nStr, '65537', mm, ss); const ref = verificaOpenSsl(k, mm, ss);
      if (sql !== ref) divergencias.push(`${nome}: sql=${sql} openssl=${ref}`);
      if (nome === 'valida' && sql) validas++;
      if (nome !== 'valida' && sql) aceitasMutadas++;
    }
  }
  ok(`D1 ${total} verificações (400 válidas + 3.200 mutadas: bit, byte, truncada, estendida, zero à esquerda, outra mensagem, outra chave, aleatória): SQL == OpenSSL em TODAS`, divergencias.length === 0 && validas === 400 && aceitasMutadas === 0, `divergencias=${divergencias.slice(0, 3).join(' | ')} validas=${validas}/400 aceitasMutadas=${aceitasMutadas}`);
}

// ---- D2 assinaturas com bytes ZERO à esquerda (s < 2^2040): o comprimento fixo de 256 bytes preserva o zero; sem o zero (255 bytes) é recusada
{
  const k = novaChave(); const wk = await crypto.webcrypto.subtle.importKey('pkcs8', k.privateKey.export({ format: 'der', type: 'pkcs8' }), { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  let achadas = 0, certas = 0, semZeroAceitas = 0, webIgualOpenSsl = 0, tentativas = 0;
  while (achadas < 6 && tentativas < 6000) {
    tentativas++; const m = rnd(32); const s = assina(k, m);
    if (s[0] !== 0) continue;
    achadas++;
    if (await verifica(k.nStr, '65537', m, s)) certas++;
    if (await verifica(k.nStr, '65537', m, s.subarray(1))) semZeroAceitas++;
    const sw = Buffer.from(await crypto.webcrypto.subtle.sign('RSASSA-PKCS1-v1_5', wk, m)); // RSASSA-PKCS1-v1_5 é determinístico: WebCrypto e OpenSSL dão os MESMOS bytes
    if (sw.equals(s) && sw.length === 256) webIgualOpenSsl++;
  }
  ok(`D2 ${achadas} assinaturas com byte 0x00 à esquerda (achadas em ${tentativas} tentativas): aceitas com 256 bytes, recusadas com 255; WebCrypto e OpenSSL produzem bytes idênticos`, achadas === 6 && certas === 6 && semZeroAceitas === 0 && webIgualOpenSsl === 6, `${certas}/${achadas} ${semZeroAceitas} ${webIgualOpenSsl}`);
}

// ---- D3 aritmética de `numeric` do PostgreSQL contra BigInt (modexp, bytes<->número, valores em fronteiras de 256)
{
  const modexp = (b, e, m) => { let r = 1n; b %= m; while (e > 0n) { if (e & 1n) r = (r * b) % m; e >>= 1n; b = (b * b) % m; } return r; };
  const hex = (x, n) => x.toString(16).padStart(n * 2, '0');
  let erros = [];
  for (let i = 0; i < 60; i++) {
    const n = big(rnd(256)) | (1n << 2047n) | 1n; const b = big(rnd(256)) % n; const e = i < 5 ? BigInt(i + 1) : (i === 5 ? 65537n : big(rnd(1 + rint(40))));
    const sql = (await q('select private.inventario_modexp($1::numeric,$2::numeric,$3::numeric)::text r', [b.toString(), e.toString(), n.toString()])).rows[0].r;
    if (sql !== modexp(b, e, n).toString()) erros.push(`modexp#${i}`);
  }
  const fronteiras = [0n, 1n, 255n, 256n, 257n, 65535n, 65536n, (1n << 2040n) - 1n, 1n << 2040n, (1n << 2048n) - 1n, (1n << 2047n), (1n << 1024n) + 255n, 0xff00ff00ffn];
  for (const x of fronteiras) {
    const r = (await q('select encode(private.inventario_num_bytes($1::numeric,256),$$hex$$) h', [x.toString()])).rows[0].h;
    if (r !== hex(x, 256)) erros.push(`num_bytes(${x.toString(16).slice(0, 12)})`);
    const volta = (await q('select private.inventario_bytes_num(decode($1,$$hex$$))::text r', [hex(x, 256)])).rows[0].r;
    if (volta !== x.toString()) erros.push(`bytes_num(${x.toString(16).slice(0, 12)})`);
  }
  for (let i = 0; i < 40; i++) { // ida e volta com bytes aleatórios (inclusive com zeros à esquerda e no meio)
    const b = rnd(256); if (i % 4 === 0) b[0] = 0; if (i % 4 === 1) { b[0] = 0; b[1] = 0; } if (i % 4 === 2) b.fill(0, 100, 140);
    const num = (await q('select private.inventario_bytes_num($1::bytea)::text r', [b])).rows[0].r;
    const volta = (await q('select private.inventario_num_bytes($1::numeric,256) b', [num])).rows[0].b;
    if (num !== big(b).toString() || !Buffer.from(volta).equals(b)) erros.push(`roundtrip#${i}`);
  }
  const excesso = (await q('select private.inventario_num_bytes($1::numeric,256) b', [(1n << 2048n).toString()])).rows[0].b; // não cabe em 256 bytes: nulo, nunca truncado
  ok('D3 aritmética numeric do PostgreSQL == BigInt: 60 modexp de 2048 bits (e=1..5, 65537, aleatórios), 13 fronteiras de 256, 40 ida-e-volta com zeros; valor que não cabe devolve NULL', erros.length === 0 && excesso === null, erros.join(',') || `excesso=${excesso}`);
}

// ---- D4 chaves malformadas: NaN, ±Infinity, escala (x.0), negativa, zero: nem entram na tabela nem são aceitas pelo verificador (e nunca lançam exceção)
{
  const k = novaChave(); const m = rnd(20); const s = assina(k, m);
  const tenta = async (v) => { try { await q('begin'); await q(`insert into private.inventario_chaves_assinatura(kid, modulo, expoente) values ($1, $2::numeric, 65537)`, ['malformada-' + rint(1e9), v]); await q('rollback'); return 'ACEITA'; } catch (e) { await q('rollback'); return e.code; } };
  const verdictos = {};
  for (const v of ['NaN', 'Infinity', '-Infinity', '0', '-' + k.nStr, k.nStr + '.0', k.nStr + '.5', '1e700']) {
    let ver; try { ver = await verifica(v, '65537', m, s); } catch (e) { ver = 'EXCECAO:' + e.code; }
    verdictos[v.slice(0, 12)] = { insere: await tenta(v), verifica: ver };
  }
  const nenhumaEntra = Object.entries(verdictos).filter(([v]) => v !== k.nStr.slice(0, 12) + '.0' && !v.endsWith('.0')).every(([, r]) => r.insere !== 'ACEITA');
  const semExcecao = Object.values(verdictos).every((r) => r.verifica === false || r.verifica === true);
  const escalaDecide = (await verifica(k.nStr + '.0', '65537', m, s)); // módulo inteiro escrito com escala: é o mesmo número; decidir certo (true) ou recusar (false) são ambos seguros, mas NUNCA lançar
  ok('D4 módulo NaN/±Infinity/0/negativo/fracionário/1e700 não entra na tabela de chaves (nenhum aceito) e o verificador nunca lança exceção; módulo com escala ".0" decide sem erro', nenhumaEntra && semExcecao && typeof escalaDecide === 'boolean', JSON.stringify(verdictos).slice(0, 400));
}

// ---- D5 a chave pública cadastrada pela ferramenta/ SPKI: o módulo extraído do DER (SPKI) é o mesmo do JWK (evita erro de conversão ao cadastrar)
{
  const k = novaChave(); const spki = k.publicKey.export({ format: 'der', type: 'spki' });
  const jwk = k.publicKey.export({ format: 'jwk' });
  // SPKI de RSA-2048: ... INTEGER n (257 bytes com 0x00 inicial) INTEGER e
  const i = spki.indexOf(Buffer.from([0x02, 0x82, 0x01, 0x01, 0x00]));
  const nSpki = i >= 0 ? big(spki.subarray(i + 5, i + 5 + 256)) : -1n;
  ok('D5 o módulo extraído do SPKI (DER) é idêntico ao do JWK usado no cadastro (sem erro de conversão de endianness/zero inicial)', nSpki === big(b64u(jwk.n)) && nSpki === k.n);
}

await c.end();
console.log(out.join('\n'));
console.log(`\n${pass} PASS / ${fail} FAIL`);
process.exit(fail ? 1 : 0);
