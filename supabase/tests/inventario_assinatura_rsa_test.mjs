// Verificador RSASSA-PKCS1-v1_5/SHA-256 em PL/pgSQL (private.inventario_rsa_sha256_verifica) — PostgreSQL LOCAL DESCARTÁVEL
// (porta 54329, db invtec_test, com as migrations 20261128100000 e 20261128110000 aplicadas). NUNCA toca produção.
//   node supabase/tests/inventario_assinatura_rsa_test.mjs
// Oráculos INDEPENDENTES do verificador SQL: OpenSSL (node:crypto sign/verify) e WebCrypto (o que a Edge Function usa), mais assinaturas
// "feitas à mão" com a operação RSA bruta (BigInt) para fabricar mensagens codificadas (EM) malformadas — o que um atacante tentaria.
import pg from 'pg';
import crypto from 'node:crypto';
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

const verifica = async (n, e, msg, sig) => (await q('select private.inventario_rsa_sha256_verifica($1::numeric,$2::numeric,$3::bytea,$4::bytea) ok', [n, e, msg, sig])).rows[0].ok;
const b64u = (s) => Buffer.from(s, 'base64url');
const big = (buf) => BigInt('0x' + (buf.toString('hex') || '0'));
const bytes256 = (x, len = 256) => Buffer.from(x.toString(16).padStart(len * 2, '0'), 'hex');
function modexp(b, e, m) { let r = 1n; b %= m; while (e > 0n) { if (e & 1n) r = (r * b) % m; e >>= 1n; b = (b * b) % m; } return r; }
function novaChave() {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 2048, publicExponent: 65537 });
  const jp = privateKey.export({ format: 'jwk' });
  return { privateKey, publicKey, n: big(b64u(jp.n)), d: big(b64u(jp.d)), nStr: big(b64u(jp.n)).toString() };
}
const assinaOpenSsl = (k, msg, hash = 'sha256') => crypto.sign(hash, msg, { key: k.privateKey, padding: crypto.constants.RSA_PKCS1_PADDING });
const PREFIXO256 = Buffer.from('3031300d060960864801650304020105000420', 'hex');
const sha = (m, a = 'sha256') => crypto.createHash(a).update(m).digest();
/** assinatura RSA BRUTA de uma EM (256 bytes) escolhida pelo atacante: s = EM^d mod n */
const assinaEmBruta = (k, em) => bytes256(modexp(big(em), k.d, k.n));
const emValida = (msg) => Buffer.concat([Buffer.from([0, 1]), Buffer.alloc(202, 0xff), Buffer.from([0]), PREFIXO256, sha(msg)]);

const K = novaChave();
const MSG = Buffer.from('invtec-doc-sig/v1\ninventario_id=x\n', 'utf8');
const SIG = assinaOpenSsl(K, MSG);

// ---- V01 resposta correta contra OpenSSL e WebCrypto, 12 chaves x 6 mensagens (vazia, 1 byte, UTF-8, NUL, binária, 1 MB)
{
  const mensagens = [Buffer.alloc(0), Buffer.from('a'), Buffer.from('Relatório — João/Ç ñ 中文 😀 ✓', 'utf8'), Buffer.from([0, 0, 1, 0, 255, 0]), crypto.randomBytes(1000), crypto.randomBytes(1 << 20)];
  let total = 0, certas = 0, concordaOpenSsl = 0;
  for (let i = 0; i < 12; i++) {
    const k = i === 0 ? K : novaChave();
    const wk = await crypto.webcrypto.subtle.importKey('pkcs8', k.privateKey.export({ format: 'der', type: 'pkcs8' }), { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
    for (const m of mensagens) {
      const sOpen = assinaOpenSsl(k, m); const sWeb = Buffer.from(await crypto.webcrypto.subtle.sign('RSASSA-PKCS1-v1_5', wk, m));
      total += 2;
      if (await verifica(k.nStr, '65537', m, sOpen)) certas++;
      if (await verifica(k.nStr, '65537', m, sWeb)) certas++;
      if (crypto.verify('sha256', m, { key: k.publicKey, padding: crypto.constants.RSA_PKCS1_PADDING }, sWeb)) concordaOpenSsl++;
    }
  }
  ok(`V01 ${total} assinaturas legítimas (OpenSSL e WebCrypto, 12 chaves, mensagens vazia/1 byte/UTF-8/NUL/binária/1 MB) verificam; o OpenSSL concorda com cada uma`, certas === total && concordaOpenSsl === total / 2, `${certas}/${total}`);
}
// ---- V02 ADULTERAÇÃO: inverter CADA UM dos 2048 bits da assinatura -> sempre recusada
{
  let aceitas = 0;
  for (let i = 0; i < 2048; i++) { const s = Buffer.from(SIG); s[i >> 3] ^= 1 << (i & 7); if (await verifica(K.nStr, '65537', MSG, s)) aceitas++; }
  ok('V02 inverter cada um dos 2048 bits da assinatura: NENHUM aceito', aceitas === 0, `aceitas=${aceitas}`);
}
// ---- V03 mensagem alterada: cada bit, acréscimo, truncamento, CRLF
{
  let aceitas = 0;
  for (let i = 0; i < MSG.length * 8; i++) { const m = Buffer.from(MSG); m[i >> 3] ^= 1 << (i & 7); if (await verifica(K.nStr, '65537', m, SIG)) aceitas++; }
  for (const m of [Buffer.concat([MSG, Buffer.from('\n')]), MSG.subarray(0, MSG.length - 1), Buffer.from(MSG.toString().replace(/\n/g, '\r\n')), Buffer.alloc(0)]) if (await verifica(K.nStr, '65537', m, SIG)) aceitas++;
  ok('V03 mensagem alterada (CADA bit, acréscimo, truncamento, CRLF, vazia): NENHUMA aceita com a assinatura original', aceitas === 0, `aceitas=${aceitas}`);
}
// ---- V04 tamanho e representação da assinatura
{
  const s = big(SIG);
  const r = [
    ['vazia', Buffer.alloc(0)], ['1 byte', SIG.subarray(0, 1)], ['255 bytes', SIG.subarray(0, 255)], ['257 bytes (zero à esquerda)', Buffer.concat([Buffer.from([0]), SIG])],
    ['512 bytes', Buffer.concat([SIG, SIG])], ['zeros', Buffer.alloc(256)], ['0xFF..', Buffer.alloc(256, 255)],
    ['s + n (congruente, não canônica; 257 bytes)', bytes256(s + K.n, 257)], ['s + n truncada a 256 bytes', bytes256((s + K.n) & ((1n << 2048n) - 1n))],
    ['s = n', bytes256(K.n)], ['s = n - 1', bytes256(K.n - 1n)], ['s = 1', bytes256(1n)], ['s = 0', bytes256(0n)],
  ];
  const aceitas = []; for (const [nome, sg] of r) if (await verifica(K.nStr, '65537', MSG, sg)) aceitas.push(nome);
  ok('V04 assinaturas com tamanho/representação errados (vazia, 1/255/257/512 bytes, zeros, 0xFF, s+n, s=n, n-1, 1, 0): NENHUMA aceita', aceitas.length === 0, aceitas.join(', '));
  const nulos = [await verifica(null, '65537', MSG, SIG), await verifica(K.nStr, null, MSG, SIG), await verifica(K.nStr, '65537', null, SIG), await verifica(K.nStr, '65537', MSG, null)];
  ok('V05 argumentos NULOS: devolve false (sem exceção)', nulos.every((x) => x === false));
}
// ---- V06 outros algoritmos/esquemas assinados com a MESMA chave: SHA-1/384/512 (PKCS#1 v1.5), RSA-PSS, e sha256 de outra mensagem
{
  const aceitas = [];
  for (const h of ['sha1', 'sha384', 'sha512', 'sha224']) if (await verifica(K.nStr, '65537', MSG, assinaOpenSsl(K, MSG, h))) aceitas.push(h);
  const pss = crypto.sign('sha256', MSG, { key: K.privateKey, padding: crypto.constants.RSA_PKCS1_PSS_PADDING, saltLength: 32 }); if (await verifica(K.nStr, '65537', MSG, pss)) aceitas.push('pss');
  if (await verifica(K.nStr, '65537', MSG, assinaOpenSsl(K, Buffer.from('outra')))) aceitas.push('outra-msg');
  ok('V06 assinaturas SHA-1/224/384/512, RSA-PSS e de outra mensagem com a MESMA chave: NENHUMA aceita', aceitas.length === 0, aceitas.join(', '));
}
// ---- V07 mensagens codificadas (EM) MALFORMADAS, assinadas com a chave privada (ataques de padding): só a EM exata passa
{
  const h = sha(MSG); const T = Buffer.concat([PREFIXO256, h]);
  const emOk = emValida(MSG);
  ok('V07a controle positivo: a EM exata assinada "à mão" (RSA bruta) é aceita pelo SQL e pelo OpenSSL', (await verifica(K.nStr, '65537', MSG, assinaEmBruta(K, emOk))) === true
    && crypto.verify('sha256', MSG, { key: K.publicKey, padding: crypto.constants.RSA_PKCS1_PADDING }, assinaEmBruta(K, emOk)));
  const ff = (n) => Buffer.alloc(n, 0xff);
  const pad = (cauda) => Buffer.concat([Buffer.from([0, 1]), ff(256 - 3 - cauda.length), Buffer.from([0]), cauda]);
  const T2 = Buffer.concat([Buffer.from('302f300b0609608648016503040201', 'hex'), Buffer.from('0420', 'hex'), h]); // DigestInfo SEM o NULL dos parâmetros (variante BER)
  const casos = {
    'tipo de bloco 02': Buffer.concat([Buffer.from([0, 2]), ff(202), Buffer.from([0]), T]),
    'sem o 0x00 separador': Buffer.concat([Buffer.from([0, 1]), ff(203), T]),
    'byte do PS diferente de FF': Buffer.concat([Buffer.from([0, 1]), ff(100), Buffer.from([0xfe]), ff(101), Buffer.from([0]), T]),
    'primeiro byte != 00': Buffer.concat([Buffer.from([1, 1]), ff(202), Buffer.from([0]), T]),
    'lixo depois do hash (PS menor)': Buffer.concat([Buffer.from([0, 1]), ff(198), Buffer.from([0]), T, Buffer.from([0xaa, 0xbb, 0xcc, 0xdd])]),
    'DigestInfo sem NULL (BER alternativo)': Buffer.concat([Buffer.from([0, 1]), ff(256 - 3 - T2.length), Buffer.from([0]), T2]),
    'hash de outra mensagem': Buffer.concat([Buffer.from([0, 1]), ff(202), Buffer.from([0]), PREFIXO256, sha(Buffer.from('outra'))]),
    'EM válida de SHA-1 (outro algoritmo)': pad(Buffer.concat([Buffer.from('3021300906052b0e03021a05000414', 'hex'), sha(MSG, 'sha1')])),
    'OID de SHA-1 com hash de 32 bytes': pad(Buffer.concat([Buffer.from('3021300906052b0e03021a05000414', 'hex'), h])),
    'PS com 7 bytes + enchimento 00': Buffer.concat([Buffer.from([0, 1]), ff(7), Buffer.from([0]), Buffer.alloc(195, 0), Buffer.from([0]), T].slice(0, 5)),
    'hash truncado (31 bytes) com PS maior': pad(Buffer.concat([PREFIXO256, h.subarray(0, 31)])),
    'bytes de preenchimento zerados': Buffer.alloc(256),
  };
  casos['PS com 7 bytes + enchimento 00'] = Buffer.concat([Buffer.from([0, 1]), ff(7), Buffer.from([0]), Buffer.alloc(256 - 2 - 7 - 1 - T.length, 0x11), T]);
  const aceitas = [];
  for (const [nome, em] of Object.entries(casos)) { if (em.length !== 256) throw new Error(`EM de teste com ${em.length} bytes: ${nome}`); if (await verifica(K.nStr, '65537', MSG, assinaEmBruta(K, em))) aceitas.push(nome); }
  ok(`V07b ${Object.keys(casos).length} codificações EM malformadas assinadas com a chave privada (ataques de padding): NENHUMA aceita (a EM é comparada inteira)`, aceitas.length === 0, aceitas.join(' | '));
}
// ---- V08 chave: módulo/expoente inválidos recusados pelo verificador (defesa em profundidade)
{
  const mod2047 = (1n << 2046n) + 1n; const mod2049 = (1n << 2048n) + 1n; const par = K.n - 1n;
  const r = [await verifica(K.nStr, '3', MSG, SIG), await verifica(K.nStr, '17', MSG, SIG), await verifica(mod2047.toString(), '65537', MSG, SIG), await verifica(mod2049.toString(), '65537', MSG, SIG),
    await verifica(par.toString(), '65537', MSG, SIG), await verifica('12345', '65537', MSG, SIG), await verifica(K.nStr + '.5', '65537', MSG, SIG), await verifica(K.nStr, '65537.0000001', MSG, SIG)];
  ok('V08 módulo de 2047/2049 bits, par, minúsculo, fracionário, expoente 3/17/fracionário: o verificador recusa', r.every((x) => x === false), JSON.stringify(r));
}
// ---- V09 tabela de chaves públicas: validação na inserção, imutabilidade, revogação set-once, sem apagar
{
  const tenta = async (sql, p) => { try { await q('begin'); await q(sql, p); await q('commit'); return null; } catch (e) { await q('rollback'); return e; } };
  const ins = (kid, n, e = '65537') => tenta(`insert into private.inventario_chaves_assinatura(kid, modulo, expoente) values ($1, $2::numeric, $3::numeric)`, [kid, n, e]);
  const rej = [await ins('k-e3', K.nStr, '3'), await ins('k-peq', '12345'), await ins('k-2047', mod2047()), await ins('k-2049', ((1n << 2048n) + 1n).toString()), await ins('k-par', (K.n - 1n).toString()), await ins('K_MAIUSCULA', K.nStr), await ins('', K.nStr), await ins('k-frac', K.nStr + '.5')];
  function mod2047() { return ((1n << 2046n) + 1n).toString(); }
  ok('V09a inserir chave inválida (e=3, pequena, 2047/2049 bits, par, kid inválido, fracionária) é recusado', rej.every((e) => e !== null), rej.map((e) => e?.code ?? 'ACEITA').join(','));
  const okIns = await ins('k-teste-v09', K.nStr);
  ok('V09b chave RSA-2048/65537 válida é aceita', okIns === null, okIns?.message);
  const upd = [await tenta(`update private.inventario_chaves_assinatura set modulo = modulo + 2 where kid='k-teste-v09'`), await tenta(`update private.inventario_chaves_assinatura set kid='outra' where kid='k-teste-v09'`), await tenta(`update private.inventario_chaves_assinatura set ativa_desde = now() - interval '1 day' where kid='k-teste-v09'`),
    await tenta(`delete from private.inventario_chaves_assinatura where kid='k-teste-v09'`), await tenta(`truncate private.inventario_chaves_assinatura`)];
  ok('V09c alterar módulo/kid/ativa_desde, apagar e truncar a chave: recusado (42501)', upd.every((e) => e?.code === '42501'), upd.map((e) => e?.code ?? 'ACEITO').join(','));
  const rev = await tenta(`update private.inventario_chaves_assinatura set revogada_em = now(), comprometida_desde = now() where kid='k-teste-v09'`);
  const rev2 = await tenta(`update private.inventario_chaves_assinatura set revogada_em = now() + interval '1 day' where kid='k-teste-v09'`);
  const rev3 = await tenta(`update private.inventario_chaves_assinatura set comprometida_desde = null where kid='k-teste-v09'`);
  ok('V09d revogar/comprometer vale UMA vez (set-once): a segunda tentativa e o "desfazer" são recusados', rev === null && rev2?.code === '42501' && rev3?.code === '42501', `${rev?.code} ${rev2?.code} ${rev3?.code}`);
}
// ---- V10 quem não é dono NÃO acessa chaves nem verificador: service_role, authenticated e anon
{
  const tenta = async (papel, sql) => { try { await q('begin'); await q(`set local role ${papel}`); await q(sql); await q('rollback'); return null; } catch (e) { await q('rollback'); return e; } };
  const alvos = [`select * from private.inventario_chaves_assinatura`, `insert into private.inventario_chaves_assinatura(kid,modulo) values ('x','1')`,
    `select private.inventario_rsa_sha256_verifica(1,65537,'\\x00','\\x00')`, `select private.inventario_assinatura_verifica('k','\\x00','\\x00')`,
    `select private.inventario_assinatura_mensagem(gen_random_uuid(),'RELATORIO_GERAL',1,'a','b','c','d',1,'p','g','k')`];
  const res = []; for (const p of ['service_role', 'authenticated', 'anon']) for (const a of alvos) res.push([p, (await tenta(p, a))?.code ?? 'ACESSOU']);
  ok('V10 service_role/authenticated/anon: sem acesso à tabela de chaves, ao verificador e ao construtor de mensagem (42501)', res.every(([, cd]) => cd === '42501'), res.filter(([, cd]) => cd !== '42501').join(' | '));
}
// ---- V11 verificação por kid (estados)
{
  const m = MSG; const st = async (kid, s) => (await q('select private.inventario_assinatura_verifica($1,$2::bytea,$3::bytea) r', [kid, m, s])).rows[0].r;
  await q(`insert into private.inventario_chaves_assinatura(kid, modulo) values ('k-v11', $1::numeric) on conflict do nothing`, [K.nStr]);
  const r = [await st('k-v11', SIG), await st('k-v11', Buffer.alloc(256)), await st('nao-existe', SIG)];
  ok('V11 verificação por kid: OK / ASSINATURA_INVALIDA / CHAVE_INEXISTENTE', r.join() === 'OK,ASSINATURA_INVALIDA,CHAVE_INEXISTENTE', r.join());
}
// ---- V12 a mensagem canônica: formato exato, estável, sem ambiguidade
{
  const m = (await q(`select encode(private.inventario_assinatura_mensagem('11111111-1111-4111-8111-111111111111'::uuid,'RELATORIO_GERAL',3,$1,$2,$3,$4,1234,'a/b/c.pdf','edge:x:v:gerado-no-servidor:u','k1'),'escape') t`, ['a'.repeat(64), 'b'.repeat(64), 'c'.repeat(64), 'd'.repeat(64)])).rows[0].t;
  const esperado = ['invtec-doc-sig/v1', 'inventario_id=11111111-1111-4111-8111-111111111111', 'tipo=RELATORIO_GERAL', 'revisao=3', `dossie_sha256=${'a'.repeat(64)}`, `resultado_hash=${'b'.repeat(64)}`, `texto_sha256=${'c'.repeat(64)}`,
    `documento_sha256=${'d'.repeat(64)}`, 'tamanho_bytes=1234', 'storage_path=a/b/c.pdf', 'gerador=edge:x:v:gerado-no-servidor:u', 'kid=k1', ''].join('\n');
  const nulo = (await q(`select private.inventario_assinatura_mensagem('11111111-1111-4111-8111-111111111111'::uuid,'RELATORIO_GERAL',3,null,'b','c','d',1,'p','g','k') r`)).rows[0].r;
  ok('V12 mensagem canônica: formato EXATO (12 linhas, LF, "chave=valor"); campo nulo => mensagem nula (nunca assina "vazio")', m === esperado && nulo === null);
}

await c.end();
console.log(out.join('\n'));
console.log(`\n${pass} PASS / ${fail} FAIL`);
process.exit(fail ? 1 : 0);
