// InvTec — diagramador DETERMINÍSTICO do PDF oficial do inventário, executado NO SERVIDOR (Edge Function).
//
// Entrada: o TEXTO CANÔNICO produzido pelo banco (private.inventario_documento_texto). Este módulo não conhece o dossiê, não
// interpreta dados e não recebe nada do cliente: só quebra linhas, pagina e escreve o PDF. O texto visível do PDF é, por
// construção, o texto do banco (com TAB -> dois espaços e quebras de linha automáticas).
//
// v2 (hardening):
//   * UNICODE: a fonte Roboto Regular (Apache-2.0) é EMBUTIDA (TrueType, Type0/Identity-H) e cada caractere ganha um CID próprio
//     com ToUnicode exato -> acentos, símbolos e qualquer caractere que a fonte tenha são preservados (a extração de texto do PDF
//     devolve o mesmo texto). O que a fonte NÃO tem NUNCA vira '?': aparece como `<U+XXXX>` (visível, reversível) e é CONTADO
//     (rodapé do documento + metadado). O texto íntegro continua nos oficiais JSON/TXT (UTF-8).
//   * MEMÓRIA: processamento incremental. O texto é medido uma vez (só offsets), e cada página é montada, comprimida e solta antes
//     da próxima; o dossiê nunca está na Edge Function. Os únicos buffers grandes são o texto e os PDFs comprimidos.
//   * Sem datas, sem ids aleatórios, sem imagens. A compressão `deflate` é determinística POR RUNTIME (não entre versões).
//
// Layout simples de propósito: serve à fidelidade (texto = banco), não à estética do relatório do aplicativo.

import { FONTE_ROBOTO_DEFLATE_B64, FONTE_ROBOTO_SHA256 } from "./fonte_roboto.ts";
import { type FonteTtf, lerFonteTtf } from "./ttf.ts";

export const GERADOR_VERSAO = "pdf-oficial-v2";

const PAGINA_L = 595, PAGINA_A = 842, MARGEM_X = 30, FONTE = 7, ENTRELINHA = 8.5;
const LARGURA_UTIL = PAGINA_L - 2 * MARGEM_X;
const LINHAS_POR_PAGINA = 88;
const RECUO = "    ";

let fonteCache: FonteTtf | null = null;
/** Reconstrói a fonte (subset em deflate+base64), CONFERE o SHA-256 do TTF e a guarda em cache. Falha fechada se divergir. */
export async function prepararFonte(): Promise<FonteTtf> {
  if (fonteCache) return fonteCache;
  if (typeof DecompressionStream === "undefined") throw new Error("DecompressionStream indisponível neste runtime.");
  const bin = atob(FONTE_ROBOTO_DEFLATE_B64);
  const z = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) z[i] = bin.charCodeAt(i);
  const rs = new ReadableStream({ start(c) { c.enqueue(z); c.close(); } }).pipeThrough(new DecompressionStream("deflate"));
  const b = new Uint8Array(await new Response(rs).arrayBuffer());
  const h = await crypto.subtle.digest("SHA-256", b);
  const hex = Array.from(new Uint8Array(h)).map((x) => x.toString(16).padStart(2, "0")).join("");
  if (hex !== FONTE_ROBOTO_SHA256) throw new Error("Fonte embutida corrompida (SHA-256 diverge do esperado).");
  const f = lerFonteTtf(b);
  if ((f.fsType & 0x0002) !== 0) throw new Error("A fonte não permite embutir."); // fsType 2 = restrita
  fonteCache = f;
  return f;
}

export function fonteOficial(): FonteTtf {
  if (!fonteCache) throw new Error("Fonte não preparada: chame prepararFonte() antes.");
  return fonteCache;
}

function ascii(s: string): Uint8Array {
  const b = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) b[i] = s.charCodeAt(i) & 0xff;
  return b;
}

async function deflate(b: Uint8Array): Promise<Uint8Array> {
  if (typeof CompressionStream === "undefined") throw new Error("CompressionStream indisponível neste runtime.");
  // ReadableStream com o próprio buffer (sem Blob): evita uma cópia por página e reduz o pico de memória externa (medido: -35 MB)
  const rs = new ReadableStream({ start(c) { c.enqueue(b); c.close(); } }).pipeThrough(new CompressionStream("deflate"));
  return new Uint8Array(await new Response(rs).arrayBuffer());
}

/** Escapa o texto para o preâmbulo ASCII do PDF (metadados): tudo fora de ASCII imprimível vira espaço. */
function metaAscii(s: string): string {
  return s.replace(/[^\x20-\x7e]/g, " ").replace(/[\\()]/g, (c) => "\\" + c);
}

export interface MetaPdf { tipo: string; revisao: number; hashResultado: string; dossieSha: string; textoSha?: string }
export interface ResultadoPdf { bytes: Uint8Array; paginas: number; substituidos: number; glifos: number; linhas: number }

/** Buffer de bytes reutilizável (evita uma alocação por página). */
class Saida {
  buf = new Uint8Array(1 << 18);
  n = 0;
  garantir(extra: number) {
    if (this.n + extra <= this.buf.length) return;
    let t = this.buf.length;
    while (t < this.n + extra) t *= 2;
    const novo = new Uint8Array(t);
    novo.set(this.buf.subarray(0, this.n));
    this.buf = novo;
  }
  str(s: string) { this.garantir(s.length); for (let i = 0; i < s.length; i++) this.buf[this.n++] = s.charCodeAt(i) & 0xff; }
  zerar() { this.n = 0; }
  visao() { return this.buf.subarray(0, this.n); }
}

const HEX = ascii("0123456789ABCDEF");

export async function renderizarPdf(texto: string, meta: MetaPdf): Promise<ResultadoPdf> {
  await prepararFonte();
  const fonte = fonteOficial();
  const upm = fonte.unidadesPorEm;
  const limite = Math.floor((LARGURA_UTIL * upm) / FONTE);
  const avanco = fonte.avanco, gidDe = fonte.bmp;

  // 1) texto SEM CÓPIAS: não se cria uma versão "convertida" do texto (14 MB em UTF-16 para 7 MB de conteúdo). A conversão é feita
  //    na medida e na emissão: TAB = dois espaços; caractere sem glifo = `<U+XXXX>` visível (NUNCA '?'), atômico e contado.
  for (let c = 0x20; c <= 0x7e; c++) if (gidDe[c] === 0) throw new Error("A fonte oficial não cobre o ASCII imprimível.");
  const temGlifo = (cp: number) => (cp >= 0x20 && cp <= 0x7e) || (cp >= 0xa0 && cp <= 0xffff && gidDe[cp] !== 0);
  const escapeDe = (cp: number) => `<U+${cp.toString(16).toUpperCase().padStart(4, "0")}>`;
  const cpEm = (s: string, i: number): number => {
    const c = s.charCodeAt(i);
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
      const d = s.charCodeAt(i + 1);
      if (d >= 0xdc00 && d <= 0xdfff) return ((c - 0xd800) << 10) + (d - 0xdc00) + 0x10000;
    }
    return c;
  };
  const wTexto = (s: string) => { let w = 0; for (let k = 0; k < s.length; k++) w += avanco[gidDe[s.charCodeAt(k)]]; return w; };
  const wEspaco = avanco[gidDe[0x20]];
  const wCp = (cp: number): number => cp === 9 ? 2 * wEspaco : temGlifo(cp) ? avanco[gidDe[cp]] : wTexto(escapeDe(cp));
  const ehEspaco = (c: number) => c === 32 || c === 9;

  // contagem dos caracteres sem glifo (uma varredura só nos não-ASCII)
  let substituidos = 0;
  {
    const re = /[^\n\t\x20-\x7e]/gu;
    let m: RegExpExecArray | null;
    while ((m = re.exec(texto)) !== null) if (!temGlifo(m[0].codePointAt(0)!)) substituidos++;
  }
  let t = texto;
  const principal = texto.length;

  // 2) medida: quebra por LARGURA real dos glifos; guarda só offsets (início/fim/continuação) de cada linha física
  const ini: number[] = [], fim: number[] = [], cont: number[] = [];
  const wRecuo = RECUO.length * wEspaco;
  const medir = (de: number, ate: number) => {
    let p = de;
    while (p <= ate) {
      let e = t.indexOf("\n", p);
      if (e < 0 || e > ate) e = ate;
      let a = p, continuacao = 0;
      while (true) {
        const teto = limite - (continuacao ? wRecuo : 0);
        let w = 0, ultEsp = -1, wAteEsp = 0, i = a, quebrou = false;
        while (i < e) {
          const cp = cpEm(t, i);
          const gw = wCp(cp);
          if (w + gw > teto && i > a) { quebrou = true; break; }
          if (ehEspaco(cp)) { ultEsp = i; wAteEsp = w; }
          w += gw;
          i += cp > 0xffff ? 2 : 1;
        }
        if (!quebrou) { let f = e; while (f > a && ehEspaco(t.charCodeAt(f - 1))) f--; ini.push(a); fim.push(f); cont.push(continuacao); break; }
        let f: number, prox: number;
        if (ultEsp > a && wAteEsp >= teto * 0.4) { f = ultEsp; prox = ultEsp + 1; } else { f = i; prox = i; }
        let ff = f; while (ff > a && ehEspaco(t.charCodeAt(ff - 1))) ff--;
        ini.push(a); fim.push(ff); cont.push(continuacao);
        while (prox < e && ehEspaco(t.charCodeAt(prox))) prox++;
        a = prox; continuacao = 1;
        if (a >= e) break;
      }
      p = e + 1;
    }
  };
  medir(0, principal);
  if (substituidos > 0) {
    // nota ao final (só nesse caso há uma cópia do texto); os offsets já medidos continuam válidos (prefixo idêntico)
    t = texto + `\n\nCaracteres sem glifo na fonte oficial, exibidos como <U+XXXX>: ${substituidos}. O texto íntegro está nos arquivos JSON e TXT oficiais (UTF-8).`;
    medir(principal + 1, t.length);
  }
  const linhas = ini.length;
  const total = Math.max(1, Math.ceil(linhas / LINHAS_POR_PAGINA));

  // 3) CIDs: um por caractere distinto (assim o ToUnicode é EXATO mesmo quando dois code points compartilham o glifo)
  const cidDe = new Uint16Array(65536);
  const cps: number[] = [0];      // cid -> code point (0 = notdef)
  const gids: number[] = [0];     // cid -> glyph id
  const cid = (cp: number) => {
    let c = cidDe[cp];
    if (c === 0) { c = cps.length; cidDe[cp] = c; cps.push(cp); gids.push(gidDe[cp]); }
    return c;
  };
  const hexCid = (out: Saida, c: number) => {
    out.buf[out.n++] = HEX[(c >> 12) & 15]; out.buf[out.n++] = HEX[(c >> 8) & 15];
    out.buf[out.n++] = HEX[(c >> 4) & 15]; out.buf[out.n++] = HEX[c & 15];
  };
  /** cabeçalho/rodapé: ASCII + travessão/acentos da fonte; o que faltar vira '*' (nunca o conteúdo do documento) */
  const hexLivre = (out: Saida, s: string) => {
    out.garantir(s.length * 4 + 4);
    out.buf[out.n++] = 0x3c;
    for (const ch of s) {
      let cp = ch.codePointAt(0)!;
      if (cp > 0xffff || gidDe[cp] === 0) cp = 0x2a;
      hexCid(out, cid(cp));
    }
    out.buf[out.n++] = 0x3e;
  };

  // 4) escrita incremental
  const partes: Uint8Array[] = [];
  const offsets: number[] = [];
  let tam = 0;
  const push = (b: Uint8Array) => { partes.push(b); tam += b.length; };
  const pushS = (s: string) => push(ascii(s));
  const objeto = (n: number, conteudo: string) => { offsets[n] = tam; pushS(`${n} 0 obj\n${conteudo}\nendobj\n`); };
  const fluxo = async (n: number, dict: string, dados: Uint8Array, comprimir: boolean) => {
    const z = comprimir ? await deflate(dados) : dados;
    offsets[n] = tam;
    pushS(`${n} 0 obj\n<< ${dict} /Length ${z.length}${comprimir ? " /Filter /FlateDecode" : ""} >>\nstream\n`);
    push(z);
    pushS("\nendstream\nendobj\n");
  };
  const nPag = (i: number) => 10 + i * 2;
  const nCont = (i: number) => 11 + i * 2;

  pushS("%PDF-1.5\n%\xe2\xe3\xcf\xd3\n");
  const out = new Saida();
  const rod1 = `invtec-resultado:${meta.hashResultado}`;
  const rod2 = `invtec-dossie:${meta.dossieSha} invtec-tipo:${meta.tipo} invtec-revisao:${meta.revisao}`;
  const yTopo = PAGINA_A - 28;
  for (let pg = 0; pg < total; pg++) {
    out.zerar();
    out.str(`BT\n/F1 ${FONTE} Tf\n${ENTRELINHA} TL\n${MARGEM_X} ${yTopo} Td\n`);
    hexLivre(out, `INVTEC — ${meta.tipo} — revisão ${meta.revisao} — página ${pg + 1}/${total}`);
    out.str(` Tj\n0 -${ENTRELINHA * 1.5} Td\n`);
    const de = pg * LINHAS_POR_PAGINA, ate = Math.min(linhas, de + LINHAS_POR_PAGINA);
    for (let k = de; k < ate; k++) {
      if (ini[k] === fim[k] && !cont[k]) { out.str("T*\n"); continue; } // linha em branco
      out.garantir((fim[k] - ini[k] + RECUO.length) * 8 + 16);
      out.buf[out.n++] = 0x3c; // <
      if (cont[k]) for (let i = 0; i < RECUO.length; i++) hexCid(out, cid(0x20));
      for (let i = ini[k]; i < fim[k];) {
        const cp = cpEm(t, i);
        i += cp > 0xffff ? 2 : 1;
        if (temGlifo(cp)) hexCid(out, cid(cp));
        else if (cp === 9) { hexCid(out, cid(0x20)); hexCid(out, cid(0x20)); }
        else { const es = escapeDe(cp); out.garantir(es.length * 4 + 64); for (let q = 0; q < es.length; q++) hexCid(out, cid(es.charCodeAt(q))); }
      }
      out.buf[out.n++] = 0x3e; // >
      out.str(" Tj\nT*\n");
    }
    out.str(`ET\nBT\n/F1 ${FONTE} Tf\n${MARGEM_X} 28 Td\n`);
    hexLivre(out, rod1);
    out.str(` Tj\n0 -${ENTRELINHA} Td\n`);
    hexLivre(out, rod2);
    out.str(" Tj\nET\n");
    await fluxo(nCont(pg), "", out.visao(), true);
    objeto(nPag(pg), `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${PAGINA_L} ${PAGINA_A}] /Resources << /Font << /F1 3 0 R >> >> /Contents ${nCont(pg)} 0 R >>`);
  }

  // 5) objetos que dependem dos CIDs usados (escritos por último; os números são fixos)
  objeto(1, "<< /Type /Catalog /Pages 2 0 R >>");
  objeto(2, `<< /Type /Pages /Count ${total} /Kids [${Array.from({ length: total }, (_, i) => `${nPag(i)} 0 R`).join(" ")}] >>`);
  objeto(3, "<< /Type /Font /Subtype /Type0 /BaseFont /InvTec-Roboto /Encoding /Identity-H /DescendantFonts [5 0 R] /ToUnicode 9 0 R >>");
  const info = `invtec-resultado:${meta.hashResultado} invtec-dossie:${meta.dossieSha} invtec-tipo:${meta.tipo} invtec-revisao:${meta.revisao}` +
    ` gerador:${GERADOR_VERSAO}${meta.textoSha ? ` invtec-texto:${meta.textoSha}` : ""} sem-glifo:${substituidos}`;
  objeto(4, `<< /Title (INVTEC ${metaAscii(meta.tipo)} revisao ${meta.revisao}) /Subject (invtec-resultado:${metaAscii(meta.hashResultado)}) /Keywords (${metaAscii(info)}) /Producer (InvTec ${GERADOR_VERSAO}) >>`);
  const esc1000 = (v: number) => Math.round((v * 1000) / upm);
  let W = "";
  for (let c = 1; c < cps.length; c++) W += `${c} [${esc1000(avanco[gids[c]])}] `;
  objeto(5, `<< /Type /Font /Subtype /CIDFontType2 /BaseFont /InvTec-Roboto /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor 6 0 R /CIDToGIDMap 8 0 R /DW 0 /W [ ${W}] >>`);
  objeto(6, `<< /Type /FontDescriptor /FontName /InvTec-Roboto /Flags 32 /FontBBox [${fonte.bbox.map(esc1000).join(" ")}] /ItalicAngle 0 /Ascent ${esc1000(fonte.ascent)} /Descent ${esc1000(fonte.descent)} /CapHeight ${esc1000(fonte.capHeight)} /StemV 80 /FontFile2 7 0 R >>`);
  await fluxo(7, `/Length1 ${fonte.bytes.length}`, fonte.bytes, true);
  const mapa = new Uint8Array(cps.length * 2);
  for (let c = 0; c < cps.length; c++) { mapa[c * 2] = gids[c] >> 8; mapa[c * 2 + 1] = gids[c] & 255; }
  await fluxo(8, "", mapa, true);
  let tu = "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n";
  const h4 = (v: number) => v.toString(16).toUpperCase().padStart(4, "0");
  for (let c = 1; c < cps.length; c += 100) {
    const fimB = Math.min(cps.length, c + 100);
    tu += `${fimB - c} beginbfchar\n`;
    for (let k = c; k < fimB; k++) tu += `<${h4(k)}> <${h4(cps[k])}>\n`;
    tu += "endbfchar\n";
  }
  tu += "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n";
  await fluxo(9, "", ascii(tu), true);

  const nObjs = 10 + total * 2;
  const xref = tam;
  let x = `xref\n0 ${nObjs}\n0000000000 65535 f \n`;
  for (let n = 1; n < nObjs; n++) x += `${String(offsets[n]).padStart(10, "0")} 00000 n \n`;
  x += `trailer\n<< /Size ${nObjs} /Root 1 0 R /Info 4 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  pushS(x);

  const bytes = new Uint8Array(tam);
  let o = 0;
  for (const q of partes) { bytes.set(q, o); o += q.length; }
  return { bytes, paginas: total, substituidos, glifos: cps.length - 1, linhas };
}
