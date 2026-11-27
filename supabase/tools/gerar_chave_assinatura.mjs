// InvTec — gera o par RSA-2048 de ASSINATURA dos documentos oficiais do inventário (RSASSA-PKCS1-v1_5 / SHA-256, WebCrypto).
//
// uso:  node supabase/tools/gerar_chave_assinatura.mjs <kid> <arquivo-da-chave-privada>
//   kid      identificador da chave, ex.: edge-2026-1  (minúsculas, dígitos, '.', '_' e '-'; até 40 caracteres)
//   arquivo  onde gravar a chave PRIVADA (PKCS#8 em base64, uma linha). DEVE ficar FORA do repositório e não pode existir.
//
// O que a ferramenta faz:
//   * gera o par e grava a chave PRIVADA só no arquivo informado (permissão 0600 onde o sistema suportar);
//   * IMPRIME apenas material PÚBLICO: o SQL de cadastro da chave pública, a impressão digital (SHA-256 do SPKI) e os nomes dos segredos;
//   * NUNCA imprime, registra em log nem coloca a chave privada em argumento de linha de comando.
//
// O que fazer depois (fora desta ferramenta, com autorização, em ambiente de TESTE antes de produção):
//   1. executar o SQL impresso como DONO do banco (a tabela private.inventario_chaves_assinatura não é acessível a service_role);
//   2. cadastrar os segredos da Edge Function lendo o arquivo (ex.: `supabase secrets set INVTEC_ASSINATURA_CHAVE_PKCS8="$(cat <arquivo>)"`
//      e INVTEC_ASSINATURA_KID=<kid>) a partir de um terminal de confiança — o valor não deve passar por chat, ticket, e-mail ou ferramenta de IA;
//   3. apagar o arquivo local (ou guardá-lo em cofre) e conferir a impressão digital impressa aqui com a que o banco registrou.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const { subtle } = crypto.webcrypto;
const [, , kid, destino] = process.argv;
if (!kid || !destino || !/^[a-z0-9][a-z0-9._-]{0,39}$/.test(kid)) {
  console.error('uso: node gerar_chave_assinatura.mjs <kid> <arquivo-da-chave-privada>\n  kid: ^[a-z0-9][a-z0-9._-]{0,39}$');
  process.exit(2);
}
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const alvo = path.resolve(destino);
const rel = path.relative(repo, alvo);
if (rel === '' || (!rel.startsWith('..') && !path.isAbsolute(rel))) {
  console.error(`RECUSADO: o arquivo da chave privada não pode ficar dentro do repositório (${repo}).`);
  process.exit(2);
}
if (fs.existsSync(alvo)) { console.error('RECUSADO: o arquivo já existe (a ferramenta não sobrescreve chaves).'); process.exit(2); }
if (!fs.existsSync(path.dirname(alvo))) { console.error('RECUSADO: a pasta de destino não existe.'); process.exit(2); }

const par = await subtle.generateKey({ name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign', 'verify']);
const jwk = await subtle.exportKey('jwk', par.publicKey);
const spki = Buffer.from(await subtle.exportKey('spki', par.publicKey));
const pkcs8 = Buffer.from(await subtle.exportKey('pkcs8', par.privateKey));
const n = BigInt('0x' + Buffer.from(jwk.n, 'base64url').toString('hex')).toString();
const e = BigInt('0x' + Buffer.from(jwk.e, 'base64url').toString('hex')).toString();
if (e !== '65537' || BigInt(n).toString(2).length !== 2048) { console.error('Par gerado fora do padrão exigido (RSA-2048, e=65537).'); process.exit(1); }

fs.writeFileSync(alvo, pkcs8.toString('base64') + '\n', { flag: 'wx', mode: 0o600 });
const digital = crypto.createHash('sha256').update(spki).digest('hex');

console.log(`-- chave PÚBLICA kid=${kid} — impressão digital (SHA-256 do SPKI): ${digital}`);
console.log(`-- executar como DONO do banco (ambiente de TESTE primeiro). NÃO contém segredo.`);
console.log(`insert into private.inventario_chaves_assinatura (kid, modulo, expoente, descricao)`);
console.log(`values ('${kid}', ${n}::numeric, ${e}, 'RSA-2048 SHA-256; impressão digital ${digital.slice(0, 16)}');`);
console.log('');
console.log(`-- chave privada gravada em: ${alvo}  (guarde fora do repositório; não a envie por chat/e-mail/IA)`);
console.log('-- segredos da Edge Function (valores NÃO são impressos aqui): INVTEC_ASSINATURA_CHAVE_PKCS8 (conteúdo do arquivo) e INVTEC_ASSINATURA_KID=' + kid);
