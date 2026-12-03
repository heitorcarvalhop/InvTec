// Gera supabase/functions/inventario-registrar-documento/fonte_roboto.ts a partir de assets/fonts/roboto-regular.ttf.
//   node supabase/tools/gerar_fonte_roboto.mjs
// A fonte (Roboto Regular, Apache License 2.0 — texto em assets/fonts/roboto_license.txt, copiado para a pasta da função)
// é EMBUTIDA no PDF oficial para que nomes, locais, justificativas e observações com acentos e símbolos sejam preservados.
//
// v2 (implantação): a fonte INTEIRA (171 KB; 229 KB em base64) não cabe na ferramenta de implantação inline. O módulo agora embute um
// SUBSET: os mesmos contornos (bytes de glifo idênticos aos da Roboto Regular), com Basic Latin + Latin-1 + pontuação geral usual.
// IDs de glifo preservados; glifos fora do subset ficam vazios e saem do cmap (o PDF os mostra como `<U+XXXX>`, visível e contado;
// o texto íntegro segue nos oficiais JSON/TXT). Tabelas mantidas: OS/2 cmap cvt fpgm glyf head hhea hmtx loca maxp prep.
// O subset vai em deflate+base64; pdf_oficial.ts confere o SHA-256 do TTF reconstruído (falha fechada).
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const aqui = path.dirname(fileURLToPath(import.meta.url));
const raiz = path.join(aqui, '..', '..');
const src = fs.readFileSync(path.join(raiz, 'assets', 'fonts', 'roboto-regular.ttf'));
const shaOrigem = crypto.createHash('sha256').update(src).digest('hex');
const destino = path.join(raiz, 'supabase', 'functions', 'inventario-registrar-documento');

const dv = new DataView(src.buffer, src.byteOffset, src.byteLength);
const nt = dv.getUint16(4); const T = {};
for (let i = 0; i < nt; i++) { const o = 12 + i * 16; T[src.toString('latin1', o, o + 4)] = { off: dv.getUint32(o + 8), len: dv.getUint32(o + 12) }; }
const numGlyphs = dv.getUint16(T.maxp.off + 4); const locFmt = dv.getInt16(T.head.off + 50);
const loca = []; for (let g = 0; g <= numGlyphs; g++) loca.push(locFmt === 0 ? dv.getUint16(T.loca.off + g * 2) * 2 : dv.getUint32(T.loca.off + g * 4));
const cmapOff = T.cmap.off; const ns = dv.getUint16(cmapOff + 2); let o4 = -1;
for (let i = 0; i < ns; i++) { const pid = dv.getUint16(cmapOff + 4 + i * 8), eid = dv.getUint16(cmapOff + 6 + i * 8); const off = cmapOff + dv.getUint32(cmapOff + 8 + i * 8); if (pid === 3 && eid === 1 && dv.getUint16(off) === 4) o4 = off; }
const bmp = new Map(); { const segX2 = dv.getUint16(o4 + 6); const fim = o4 + 14, ini = fim + segX2 + 2, delta = ini + segX2, rng = delta + segX2;
  for (let s = 0; s < segX2 / 2; s++) { const e = dv.getUint16(fim + s * 2), b = dv.getUint16(ini + s * 2), d = dv.getInt16(delta + s * 2), ro = dv.getUint16(rng + s * 2); if (b === 0xffff) continue;
    for (let c = b; c <= e; c++) { let g; if (ro === 0) g = (c + d) & 0xffff; else { const p = rng + s * 2 + ro + (c - b) * 2; g = dv.getUint16(p); if (g) g = (g + d) & 0xffff; } if (g) bmp.set(c, g); } } }

const quer = new Set(); for (let c = 0x20; c <= 0x7e; c++) quer.add(c); for (let c = 0xa0; c <= 0xff; c++) quer.add(c);
for (let c = 0x100; c <= 0x17f; c++) quer.add(c); // Latin Extended-A (nomes de origem estrangeira)
for (const c of [0x2013, 0x2014, 0x2018, 0x2019, 0x201a, 0x201c, 0x201d, 0x201e, 0x2020, 0x2021, 0x2022, 0x2026, 0x2030, 0x2032, 0x2033, 0x2039, 0x203a,
  0x20ac, 0x2122, 0x2190, 0x2191, 0x2192, 0x2193, 0x2212, 0x2248, 0x2260, 0x2264, 0x2265, 0x25cf, 0x2713]) quer.add(c);
const mantidos = new Map(); for (const c of [...quer].sort((a, b) => a - b)) if (bmp.has(c)) mantidos.set(c, bmp.get(c));
const gids = new Set([0]); for (const g of mantidos.values()) gids.add(g);
const pilha = [...gids];
while (pilha.length) { const g = pilha.pop(); const a = loca[g], b = loca[g + 1]; if (b <= a) continue; const base = T.glyf.off + a;
  if (dv.getInt16(base) < 0) { let p = base + 10; for (;;) { const fl = dv.getUint16(p), gi = dv.getUint16(p + 2); if (!gids.has(gi)) { gids.add(gi); pilha.push(gi); } p += 4; p += (fl & 1) ? 4 : 2; if (fl & 8) p += 2; else if (fl & 0x40) p += 4; else if (fl & 0x80) p += 8; if (!(fl & 0x20)) break; } } }

const partes = []; const novaLoca = Buffer.alloc((numGlyphs + 1) * 4); let pos = 0;
for (let g = 0; g < numGlyphs; g++) { novaLoca.writeUInt32BE(pos, g * 4); if (gids.has(g) && loca[g + 1] > loca[g]) { const d = src.subarray(T.glyf.off + loca[g], T.glyf.off + loca[g + 1]); const pad = (4 - (d.length % 4)) % 4; partes.push(d, Buffer.alloc(pad)); pos += d.length + pad; } }
novaLoca.writeUInt32BE(pos, numGlyphs * 4); const novaGlyf = Buffer.concat(partes);

const segs = []; for (const [c, g] of mantidos) { const u = segs[segs.length - 1]; if (u && c === u.fim + 1 && (g - c) === u.delta) u.fim = c; else segs.push({ ini: c, fim: c, delta: g - c }); }
segs.push({ ini: 0xffff, fim: 0xffff, delta: 1 }); const sc = segs.length; const len4 = 16 + sc * 8; const c4 = Buffer.alloc(len4);
c4.writeUInt16BE(4, 0); c4.writeUInt16BE(len4, 2); c4.writeUInt16BE(0, 4); c4.writeUInt16BE(sc * 2, 6);
const sr = 2 ** Math.floor(Math.log2(sc)) * 2; c4.writeUInt16BE(sr, 8); c4.writeUInt16BE(Math.floor(Math.log2(sc)), 10); c4.writeUInt16BE(sc * 2 - sr, 12);
segs.forEach((s, i) => { c4.writeUInt16BE(s.fim, 14 + i * 2); c4.writeUInt16BE(s.ini, 16 + sc * 2 + i * 2); c4.writeInt16BE(((s.delta + 0x8000) & 0xffff) - 0x8000, 16 + sc * 4 + i * 2); c4.writeUInt16BE(0, 16 + sc * 6 + i * 2); });
const cmap = Buffer.concat([Buffer.from([0, 0, 0, 1, 0, 3, 0, 1, 0, 0, 0, 12]), c4]);

const head = Buffer.from(src.subarray(T.head.off, T.head.off + T.head.len)); head.writeInt16BE(1, 50); head.writeUInt32BE(0, 8);
const copia = k => Buffer.from(src.subarray(T[k].off, T[k].off + T[k].len));
const tabs = { 'OS/2': copia('OS/2'), cmap, 'cvt ': T['cvt '] ? copia('cvt ') : null, fpgm: T.fpgm ? copia('fpgm') : null, glyf: novaGlyf, head, hhea: copia('hhea'), hmtx: copia('hmtx'), loca: novaLoca, maxp: copia('maxp'), prep: T.prep ? copia('prep') : null };
const nomes = Object.keys(tabs).filter(k => tabs[k]).sort();
const n = nomes.length; let off = 12 + n * 16; const dir = Buffer.alloc(12 + n * 16); dir.writeUInt32BE(0x00010000, 0); dir.writeUInt16BE(n, 4);
const e = 2 ** Math.floor(Math.log2(n)); dir.writeUInt16BE(e * 16, 6); dir.writeUInt16BE(Math.log2(e), 8); dir.writeUInt16BE(n * 16 - e * 16, 10);
const corpos = []; const soma = b => { let s = 0; const p = Buffer.concat([b, Buffer.alloc((4 - (b.length % 4)) % 4)]); for (let i = 0; i < p.length; i += 4) s = (s + p.readUInt32BE(i)) >>> 0; return s; };
nomes.forEach((k, i) => { const b = tabs[k]; const pad = (4 - (b.length % 4)) % 4; dir.write(k, 12 + i * 16, 'latin1'); dir.writeUInt32BE(soma(b), 12 + i * 16 + 4); dir.writeUInt32BE(off, 12 + i * 16 + 8); dir.writeUInt32BE(b.length, 12 + i * 16 + 12); corpos.push(b, Buffer.alloc(pad)); off += b.length + pad; });
const ttf = Buffer.concat([dir, ...corpos]);
ttf.writeUInt32BE((0xb1b0afba - soma(ttf)) >>> 0, dir.readUInt32BE(12 + nomes.indexOf('head') * 16 + 8) + 8);

const sha = crypto.createHash('sha256').update(ttf).digest('hex');
const b64 = zlib.deflateSync(ttf, { level: 9 }).toString('base64');
const linhas = b64.match(/.{1,120}/g).map((l) => `  "${l}",`).join('\n');
fs.writeFileSync(path.join(destino, 'fonte_roboto.ts'),
  `// GERADO por supabase/tools/gerar_fonte_roboto.mjs — NÃO EDITAR.
// Roboto Regular (Apache License 2.0; ver LICENSE-roboto.txt nesta pasta). Origem: assets/fonts/roboto-regular.ttf (SHA-256 abaixo).
// SUBSET (Basic Latin + Latin-1 + pontuação geral; mesmos contornos, IDs de glifo preservados), em deflate+base64.
// Embutida no PDF oficial para preservar os caracteres do conteúdo canônico (ver pdf_oficial.ts).
export const FONTE_ROBOTO_ORIGEM_SHA256 = "${shaOrigem}";
export const FONTE_ROBOTO_SHA256 = "${sha}";
export const FONTE_ROBOTO_TAMANHO = ${ttf.length};
export const FONTE_ROBOTO_DEFLATE_B64 = [
${linhas}
].join("");
`);
fs.copyFileSync(path.join(raiz, 'assets', 'fonts', 'roboto_license.txt'), path.join(destino, 'LICENSE-roboto.txt'));
console.log('fonte_roboto.ts gerado: subset', ttf.length, 'bytes (', mantidos.size, 'caracteres,', gids.size, 'glifos ), sha256', sha, '; origem', shaOrigem);
