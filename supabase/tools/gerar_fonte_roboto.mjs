// Gera supabase/functions/inventario-registrar-documento/fonte_roboto.ts a partir de assets/fonts/roboto-regular.ttf.
//   node supabase/tools/gerar_fonte_roboto.mjs
// A fonte (Roboto Regular, Apache License 2.0 — texto em assets/fonts/roboto_license.txt, copiado para a pasta da função)
// é EMBUTIDA no PDF oficial para que nomes, locais, justificativas e observações com acentos e símbolos sejam preservados.
// O TTF vai como base64 em um módulo TypeScript: a Edge Function não depende de arquivos estáticos nem de configuração extra.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const aqui = path.dirname(fileURLToPath(import.meta.url));
const raiz = path.join(aqui, '..', '..');
const ttf = fs.readFileSync(path.join(raiz, 'assets', 'fonts', 'roboto-regular.ttf'));
const sha = crypto.createHash('sha256').update(ttf).digest('hex');
const destino = path.join(raiz, 'supabase', 'functions', 'inventario-registrar-documento');
const b64 = ttf.toString('base64');
const linhas = b64.match(/.{1,120}/g).map((l) => `  "${l}",`).join('\n');
fs.writeFileSync(path.join(destino, 'fonte_roboto.ts'),
  `// GERADO por supabase/tools/gerar_fonte_roboto.mjs — NÃO EDITAR.
// Roboto Regular (Apache License 2.0; ver LICENSE-roboto.txt nesta pasta). Origem: assets/fonts/roboto-regular.ttf.
// Embutida no PDF oficial para preservar os caracteres do conteúdo canônico (ver pdf_oficial.ts).
export const FONTE_ROBOTO_SHA256 = "${sha}";
export const FONTE_ROBOTO_TAMANHO = ${ttf.length};
export const FONTE_ROBOTO_B64 = [
${linhas}
].join("");
`);
fs.copyFileSync(path.join(raiz, 'assets', 'fonts', 'roboto_license.txt'), path.join(destino, 'LICENSE-roboto.txt'));
console.log('fonte_roboto.ts gerado:', ttf.length, 'bytes, sha256', sha);
