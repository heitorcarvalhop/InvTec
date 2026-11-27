// InvTec — leitor mínimo de fontes TrueType (glyf) para o PDF oficial: cmap (formatos 4 e 12), hmtx, head, hhea, OS/2.
// Sem dependências. Não faz subsetting: a fonte inteira é embutida (Roboto Regular, ≈170 KB, ≈90 KB comprimida).

export interface FonteTtf {
  bytes: Uint8Array;
  unidadesPorEm: number;
  ascent: number;
  descent: number;
  capHeight: number;
  bbox: [number, number, number, number];
  fsType: number;
  numGlyphs: number;
  /** avanço horizontal por glyph, em unidades da fonte */
  avanco: Uint16Array;
  /** code point BMP -> glyph id (0 = sem glifo) */
  bmp: Uint16Array;
}

function tabelas(dv: DataView): Record<string, { off: number; len: number }> {
  const n = dv.getUint16(4);
  const t: Record<string, { off: number; len: number }> = {};
  for (let i = 0; i < n; i++) {
    const o = 12 + i * 16;
    const tag = String.fromCharCode(dv.getUint8(o), dv.getUint8(o + 1), dv.getUint8(o + 2), dv.getUint8(o + 3));
    t[tag] = { off: dv.getUint32(o + 8), len: dv.getUint32(o + 12) };
  }
  return t;
}

function lerCmap4(dv: DataView, off: number, bmp: Uint16Array) {
  const segX2 = dv.getUint16(off + 6);
  const seg = segX2 / 2;
  const fim = off + 14, ini = fim + segX2 + 2, delta = ini + segX2, rng = delta + segX2;
  for (let s = 0; s < seg; s++) {
    const e = dv.getUint16(fim + s * 2), b = dv.getUint16(ini + s * 2);
    const d = dv.getInt16(delta + s * 2), ro = dv.getUint16(rng + s * 2);
    if (b === 0xffff) continue;
    for (let c = b; c <= e; c++) {
      let g: number;
      if (ro === 0) g = (c + d) & 0xffff;
      else {
        const p = rng + s * 2 + ro + (c - b) * 2;
        if (p + 2 > dv.byteLength) continue;
        g = dv.getUint16(p);
        if (g !== 0) g = (g + d) & 0xffff;
      }
      if (g !== 0) bmp[c] = g;
    }
  }
}

function lerCmap12(dv: DataView, off: number, bmp: Uint16Array) {
  const n = dv.getUint32(off + 12);
  for (let i = 0; i < n; i++) {
    const o = off + 16 + i * 12;
    const a = dv.getUint32(o), b = dv.getUint32(o + 4), g0 = dv.getUint32(o + 8);
    for (let c = a; c <= b && c <= 0xffff; c++) { const g = g0 + (c - a); if (g > 0 && g < 0xffff) bmp[c] = g; }
  }
}

export function lerFonteTtf(bytes: Uint8Array): FonteTtf {
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const sig = dv.getUint32(0);
  if (sig !== 0x00010000 && sig !== 0x74727565) throw new Error("Fonte não é TrueType (glyf).");
  const T = tabelas(dv);
  for (const k of ["head", "hhea", "hmtx", "maxp", "cmap", "OS/2", "glyf", "loca"]) if (!T[k]) throw new Error(`Fonte sem a tabela ${k}.`);
  const upm = dv.getUint16(T.head.off + 18);
  const bbox: [number, number, number, number] = [dv.getInt16(T.head.off + 36), dv.getInt16(T.head.off + 38), dv.getInt16(T.head.off + 40), dv.getInt16(T.head.off + 42)];
  const numGlyphs = dv.getUint16(T.maxp.off + 4);
  const nh = dv.getUint16(T.hhea.off + 34);
  const avanco = new Uint16Array(numGlyphs);
  let ult = 0;
  for (let g = 0; g < numGlyphs; g++) {
    if (g < nh) ult = dv.getUint16(T.hmtx.off + g * 4);
    avanco[g] = ult;
  }
  const os2 = T["OS/2"].off;
  const bmp = new Uint16Array(65536);
  const nsub = dv.getUint16(T.cmap.off + 2);
  const sub: Array<{ pid: number; eid: number; off: number; fmt: number }> = [];
  for (let i = 0; i < nsub; i++) {
    const pid = dv.getUint16(T.cmap.off + 4 + i * 8), eid = dv.getUint16(T.cmap.off + 6 + i * 8);
    const off = T.cmap.off + dv.getUint32(T.cmap.off + 8 + i * 8);
    sub.push({ pid, eid, off, fmt: dv.getUint16(off) });
  }
  const s4 = sub.find((s) => s.pid === 3 && s.eid === 1 && s.fmt === 4) ?? sub.find((s) => s.pid === 0 && s.fmt === 4);
  const s12 = sub.find((s) => s.pid === 3 && s.eid === 10 && s.fmt === 12);
  if (!s4 && !s12) throw new Error("Fonte sem cmap Unicode utilizável.");
  if (s4) lerCmap4(dv, s4.off, bmp);
  if (s12) lerCmap12(dv, s12.off, bmp);
  return {
    bytes, unidadesPorEm: upm, ascent: dv.getInt16(T.hhea.off + 4), descent: dv.getInt16(T.hhea.off + 6),
    capHeight: T["OS/2"].len > 90 ? dv.getInt16(os2 + 88) : Math.round(upm * 0.7), bbox,
    fsType: dv.getUint16(os2 + 8), numGlyphs, avanco, bmp,
  };
}
