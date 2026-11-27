// InvTec — mede CPU, pico de memória e tamanho da geração dos documentos oficiais (PDF/TXT) em Node.
//
// ATENÇÃO: isto mede o NODE (V8 com sistema operacional completo), NÃO o runtime da Edge Function (Deno/Supabase, com limites de
// 256 MB de memória e 2 s de CPU por requisição). Serve para comparar versões do gerador e achar onde a memória vai; NÃO valida o limite
// real da Edge Function. Essa validação exige invocar a função implantada em um ambiente de TESTE e ler as métricas da plataforma.
//
// uso:  node supabase/tools/medir_geracao_documentos.mjs <N|arquivo.json> <RELATORIO_GERAL|PACOTE_ANALISE>
//   N            -> texto SINTÉTICO com N itens (≈ 600 caracteres por item, com acentos/travessões/TAB; mesma ordem de grandeza do texto real)
//   arquivo.json -> o texto REAL, como o banco entrega (um JSON-string: resultado de inventario_documento_texto_oficial)
// Cada medição deve rodar em PROCESSO PRÓPRIO (o pico de RSS é do processo). Reproduz UMA requisição: JSON.parse da resposta do banco ->
// geração -> SHA-256 -> Blob do upload -> 2ª passagem (download + SHA).
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const [, , alvo, tipo = 'RELATORIO_GERAL'] = process.argv;
if (!alvo) { console.error('uso: node medir_geracao_documentos.mjs <N|arquivo.json> <RELATORIO_GERAL|PACOTE_ANALISE>'); process.exit(2); }
const aqui = path.dirname(fileURLToPath(import.meta.url));
const dirFn = path.join(aqui, '..', 'functions', 'inventario-registrar-documento');

// O gerador é TypeScript; em Node >= 22.6 use --experimental-strip-types, ou aponte INVTEC_GERADOR_JS para uma versão transpilada.
const mod = tipo === 'RELATORIO_GERAL' ? await import(pathToFileURL(process.env.INVTEC_GERADOR_JS ?? path.join(dirFn, 'pdf_oficial.ts')).href) : null;

function sintetico(n) {
  const nomes = ['José da Conceição', 'Mária Ângela Pêra', 'João Batista Çalçada', 'Ana Luíza Müller', 'Antônio Ç. Nóbrega'];
  const locais = ['SALA 101 - 1º ANDAR', 'ALMOXARIFADO CENTRAL', 'LABORATÓRIO DE INFORMÁTICA 3', 'GABINETE DA DIRETORIA', 'COPA / COZINHA — BLOCO B'];
  const L = ['INVTEC — PACOTE DE ANÁLISE DO INVENTÁRIO PATRIMONIAL', 'Tipo: PACOTE_ANALISE', '', `== ITENS DA FOTOGRAFIA E RESULTADO (${n}) ==`];
  for (let i = 0; i < n; i++) {
    L.push([String(i).padStart(8, '0'), 'ENCONTRADO_SEM_DIVERGENCIA', `Notebook Dell Latitude 5520 — ${i} çãõ`, 'Notebook', 'Dell/Latitude 5520', `SN${(i * 7919).toString(36).toUpperCase()}`,
      'DISPONIVEL', 'Gerência de Tecnologia', locais[i % 5], nomes[i % 5], '-', 1, '2026-11-20T10:00:00.123456Z', '2026-11-20T10:00:00.123456Z',
      locais[(i + 1) % 5], 'BOM', nomes[(i + 2) % 5], i % 3 ? '-' : 'Equipamento com arranhões na lateral, funcionando normalmente; etiqueta parcialmente descolada.'].join('\t'));
    L.push(`${String(i).padStart(36, '0')}\t${String(i).padStart(8, '0')}\tENCONTRADO\tAUTO\tCAMERA\t${nomes[i % 5]}\t2026-11-20T10:00:00.123456Z\t2026-11-20T10:00:01.123456Z\t${locais[i % 5]}\tBOM\tválida\t-`);
  }
  return L.join('\n') + '\n';
}

const bruto = /^\d+$/.test(alvo) ? JSON.stringify(sintetico(Number(alvo))) : fs.readFileSync(alvo, 'utf8');
const rss0 = process.memoryUsage().rss;
const c0 = process.cpuUsage(), t0 = performance.now();
const texto = JSON.parse(bruto);
let bytes, extra = {};
if (tipo === 'RELATORIO_GERAL') {
  const r = await mod.renderizarPdf(texto, { tipo, revisao: 1, hashResultado: 'a'.repeat(64), dossieSha: 'd'.repeat(64) });
  bytes = r.bytes; extra = { paginas: r.paginas, semGlifo: r.substituidos, glifos: r.glifos };
} else bytes = new TextEncoder().encode(texto);
await crypto.subtle.digest('SHA-256', bytes);
const blob = new Blob([bytes]); const rel = new Uint8Array(await blob.arrayBuffer()); await crypto.subtle.digest('SHA-256', rel);
const cpu = process.cpuUsage(c0), ru = process.resourceUsage();
console.log(JSON.stringify({ tipo, textoMB: +(texto.length / 1048576).toFixed(2), arquivoMB: +(bytes.length / 1048576).toFixed(2), ...extra,
  cpuMs: Math.round((cpu.user + cpu.system) / 1000), relogioMs: Math.round(performance.now() - t0), picoRssMB: Math.round(ru.maxRSS / 1024), rssInicialMB: Math.round(rss0 / 1048576),
  aviso: 'medido em NODE; não valida o limite da Edge Function' }));
