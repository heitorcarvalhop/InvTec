// InvTec — Edge Function `inventario-registrar-documento` (autenticidade dos documentos oficiais).
//
// STATUS: ESCRITA LOCALMENTE. NÃO IMPLANTADA e NÃO TESTADA contra um projeto Supabase real (Storage, JWT e runtime
// Deno reais não foram exercitados). Depende das migrations 20261127100000, 20261128100000 e 20261128110000 (não aplicada em produção).
//
// MUDANÇA DE MODELO: o servidor deixa de aceitar o conteúdo enviado pelo cliente para os documentos OFICIAIS.
//   RELATORIO_GERAL (PDF), EXPORTACAO_DADOS (JSON) e PACOTE_ANALISE (TXT) são GERADOS AQUI a partir do dossiê canônico
//   congelado no banco (`inventario_dossie_oficial`). O corpo da requisição é IGNORADO para esses tipos: um cliente
//   modificado não consegue influenciar o conteúdo, nem "atestar" nada. O JSON ainda é conferido byte a byte pelo banco.
//   CADERNO_EVIDENCIAS continua sendo upload do cliente e é registrado como NAO_CERTIFICADO: nunca é aprovável.
//
// FLUXO:
//   1. JWT do usuário -> `inventario_pode_registrar_documento` (ADMIN/GESTOR + inventario.manage; resultado e dossiê íntegros).
//   2. Oficial: `inventario_dossie_oficial` (service_role) devolve digest, próxima revisão e, se houver, o documento já gerado
//      para o mesmo dossiê/gerador (idempotência) — NUNCA o dossiê. O TEXTO vem pronto do banco (`inventario_documento_texto_oficial`
//      / `inventario_documento_json_oficial`); aqui só se diagrama o PDF e se codifica o TXT/JSON. SHA-256 aqui, grava sem sobrescrever em caminho
//      endereçado pelo conteúdo e registra com `registrar_documento_oficial_inventario` (o banco confere dossiê, revisão,
//      objeto/tamanho e, para JSON, o texto canônico). Se a revisão mudou no meio (REVISAO_DIVERGENTE), gera de novo.
//   3. Segunda passagem: baixa o objeto gravado, recalcula o SHA-256 e chama `confirmar_integridade_documento_inventario`.
//
// ASSINATURA (hardening S28): os bytes oficiais são ASSINADOS aqui (WebCrypto, RSASSA-PKCS1-v1_5/SHA-256) com uma chave privada que
//   existe só no ambiente desta função (INVTEC_ASSINATURA_CHAVE_PKCS8 em base64 + INVTEC_ASSINATURA_KID). A assinatura vincula os
//   bytes exatos, dossiê, resultado, texto-fonte, campanha, tipo, revisão, caminho, gerador e kid. O banco só tem a chave PÚBLICA e
//   recusa registro sem assinatura válida: quem só tem a chave de serviço não consegue registrar documento oficial. Esta função NUNCA
//   assina bytes do cliente (para os tipos oficiais o corpo nem é lido). Sem chave configurada: falha fechada (500).
//
// Requisição: POST. Authorization: Bearer <JWT>; x-inventario-id: <uuid>; x-tipo: <tipo>. Corpo: só para CADERNO_EVIDENCIAS.
// Variáveis (plataforma): SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (só neste ambiente).

import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { GERADOR_VERSAO, renderizarPdf } from "./pdf_oficial.ts";
import { montarMensagem, obterAssinador } from "./assinatura.ts";

const BUCKET = "inventario-documentos";
const LIMITE_BYTES = 150 * 1024 * 1024;
const TENTATIVAS_REVISAO = 3;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const TIPOS: Record<string, { mime: string; ext: string; oficial: boolean }> = {
  RELATORIO_GERAL: { mime: "application/pdf", ext: "pdf", oficial: true },
  EXPORTACAO_DADOS: { mime: "application/json", ext: "json", oficial: true },
  PACOTE_ANALISE: { mime: "text/plain", ext: "txt", oficial: true },
  CADERNO_EVIDENCIAS: { mime: "application/pdf", ext: "pdf", oficial: false },
};

function resposta(status: number, corpo: Record<string, unknown>) {
  return new Response(JSON.stringify(corpo), { status, headers: { "content-type": "application/json" } });
}

export async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(d)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function contem(bytes: Uint8Array, texto: string, desde = 0): boolean {
  const alvo = new TextEncoder().encode(texto);
  outer: for (let i = desde; i <= bytes.length - alvo.length; i++) {
    for (let j = 0; j < alvo.length; j++) if (bytes[i + j] !== alvo[j]) continue outer;
    return true;
  }
  return false;
}

/** Só para CADERNO_EVIDENCIAS (NÃO CERTIFICADO): checagem estrutural mínima. NÃO prova autenticidade. */
export function verificarCaderno(bytes: Uint8Array, hashResultado: string): string | null {
  if (bytes.length === 0) return "Arquivo vazio.";
  if (bytes.length > LIMITE_BYTES) return "Arquivo acima do limite permitido.";
  const cab = new TextDecoder("latin1").decode(bytes.slice(0, 8));
  if (!cab.startsWith("%PDF-")) return "O arquivo não é um PDF (cabeçalho ausente).";
  if (!contem(bytes, "%%EOF", Math.max(0, bytes.length - 2048))) return "PDF truncado (marcador de fim ausente).";
  if (!contem(bytes, `invtec-resultado:${hashResultado}`)) return "O PDF não carrega a marca do resultado congelado deste inventário.";
  return null;
}

function erroDeAutenticacao(e: { code?: string; message?: string }): boolean {
  return e.code === "PGRST301" || e.code === "PGRST302" || /jwt/i.test(e.message ?? "");
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return resposta(405, { erro: "Método não permitido." });
  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const servico = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !servico) return resposta(500, { erro: "Função mal configurada." });

  const auth = req.headers.get("authorization") ?? "";
  const inventarioId = req.headers.get("x-inventario-id") ?? "";
  const tipo = req.headers.get("x-tipo") ?? "";
  if (!auth.toLowerCase().startsWith("bearer ")) return resposta(401, { erro: "Não autenticado." });
  if (!UUID.test(inventarioId) || !Object.hasOwn(TIPOS, tipo)) return resposta(400, { erro: "Parâmetros inválidos." });
  const cfg = TIPOS[tipo];

  // 1. autorização do solicitante, COM o JWT dele
  const usuario = createClient(url, anon, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
  const { data: pode, error: ePode } = await usuario.rpc("inventario_pode_registrar_documento", { p_inventario_id: inventarioId });
  if (ePode) {
    if (erroDeAutenticacao(ePode)) return resposta(401, { erro: "Não autenticado." });
    const status = ePode.code === "42501" ? 403 : ePode.code === "P0002" ? 404 : 409;
    return resposta(status, { erro: ePode.message, codigo: ePode.hint ?? ePode.code });
  }
  const hashResultado: string = pode.hash_resultado;
  const admin = createClient(url, servico, { auth: { persistSession: false } });

  if (!cfg.oficial) return await registrarCaderno(req, admin, inventarioId, tipo, cfg, hashResultado, pode.usuario_id);
  return await registrarOficial(admin, inventarioId, tipo, cfg, hashResultado, pode.usuario_id);
});

// deno-lint-ignore no-explicit-any
type Admin = any;

async function registrarCaderno(req: Request, admin: Admin, inventarioId: string, tipo: string, cfg: { mime: string; ext: string },
  hashResultado: string, usuarioId: string) {
  const declarado = Number(req.headers.get("content-length") ?? "0");
  if (declarado > LIMITE_BYTES) return resposta(413, { erro: "Arquivo acima do limite permitido." });
  const bytes = new Uint8Array(await req.arrayBuffer());
  const problema = verificarCaderno(bytes, hashResultado);
  if (problema) return resposta(422, { erro: problema, codigo: "ARQUIVO_INVALIDO" });
  const sha = await sha256Hex(bytes);
  const caminho = `${inventarioId}/${tipo}/${sha}.${cfg.ext}`;
  const gravacao = await gravar(admin, caminho, bytes, cfg.mime);
  if (gravacao.erro) return resposta(502, { erro: "Falha ao gravar no Storage.", detalhe: gravacao.erro });
  const reg = await admin.rpc("registrar_documento_inventario", {
    p_inventario_id: inventarioId, p_tipo: tipo, p_storage_path: caminho, p_tamanho_bytes: bytes.length, p_sha256: sha,
    p_resultado_hash: hashResultado,
    p_gerador: `edge:inventario-registrar-documento:arquivo-do-cliente-nao-certificado:${usuarioId}`,
  });
  if (reg.error) {
    if (gravacao.criou) await admin.storage.from(BUCKET).remove([caminho]);
    return resposta(409, { erro: reg.error.message, codigo: reg.error.hint ?? reg.error.code });
  }
  return await confirmar(admin, caminho, reg.data.documento_id, { revisao: reg.data.revisao, repetida: reg.data.repetida === true, sha256: sha, tamanho_bytes: bytes.length, natureza: "NAO_CERTIFICADO" });
}

async function gravar(admin: Admin, caminho: string, bytes: Uint8Array, mime: string): Promise<{ criou: boolean; erro?: string }> {
  const up = await admin.storage.from(BUCKET).upload(caminho, bytes, { contentType: mime, upsert: false });
  if (!up.error) return { criou: true };
  if (/already exists|Duplicate/i.test(up.error.message)) return { criou: false }; // mesmo conteúdo já gravado: idempotente
  return { criou: false, erro: up.error.message };
}

/** 2ª passagem: baixa o objeto GRAVADO, recalcula o SHA-256 e confirma no banco. */
async function confirmar(admin: Admin, caminho: string, documentoId: string, extra: Record<string, unknown>) {
  const dl = await admin.storage.from(BUCKET).download(caminho);
  if (dl.error || !dl.data) {
    return resposta(502, { erro: "Documento registrado, mas não foi possível reverificar o arquivo.", documento_id: documentoId, confirmado: false });
  }
  const gravado = new Uint8Array(await dl.data.arrayBuffer());
  const conf = await admin.rpc("confirmar_integridade_documento_inventario", { p_documento_id: documentoId, p_sha256_recalculado: await sha256Hex(gravado) });
  if (conf.error) return resposta(502, { erro: conf.error.message, documento_id: documentoId, confirmado: false });
  return resposta(conf.data.confirmado ? 200 : 409, {
    documento_id: documentoId, ...extra, confirmado: conf.data.confirmado === true,
    ...(conf.data.confirmado ? {} : { erro: "O arquivo gravado difere do enviado: integridade NÃO confirmada." }),
  });
}

/** Busca o texto canônico NO BANCO e o transforma nos bytes do documento (PDF diagramado, TXT ou JSON em UTF-8). */
async function gerarBytes(admin: Admin, inventarioId: string, tipo: string, revisao: number, hashResultado: string,
  dossieSha: string): Promise<{ bytes: Uint8Array; substituidos: number; textoSha: string } | Response> {
  if (tipo === "EXPORTACAO_DADOS") {
    const t = await admin.rpc("inventario_documento_json_oficial", { p_inventario_id: inventarioId, p_revisao: revisao });
    if (t.error || typeof t.data !== "string") return resposta(409, { erro: t.error?.message ?? "JSON canônico indisponível.", codigo: t.error?.hint ?? t.error?.code });
    const b = new TextEncoder().encode(t.data);
    return { bytes: b, substituidos: 0, textoSha: await sha256Hex(b) };
  }
  const t = await admin.rpc("inventario_documento_texto_oficial", { p_inventario_id: inventarioId, p_tipo: tipo, p_revisao: revisao, p_versao_gerador: GERADOR_VERSAO });
  if (t.error || typeof t.data !== "string") return resposta(409, { erro: t.error?.message ?? "Texto canônico indisponível.", codigo: t.error?.hint ?? t.error?.code });
  // texto-fonte: SHA-256 dos bytes UTF-8 do texto que o BANCO entregou (o banco confere este mesmo valor ao verificar a assinatura)
  const textoBytes = new TextEncoder().encode(t.data);
  const textoSha = await sha256Hex(textoBytes);
  if (tipo === "PACOTE_ANALISE") return { bytes: textoBytes, substituidos: 0, textoSha };
  const r = await renderizarPdf(t.data, { tipo, revisao, hashResultado, dossieSha });
  return { bytes: r.bytes, substituidos: r.substituidos, textoSha };
}

async function registrarOficial(admin: Admin, inventarioId: string, tipo: string, cfg: { mime: string; ext: string },
  hashResultado: string, usuarioId: string) {
  // A chave PRIVADA de assinatura só existe neste ambiente. Sem ela (ou inválida), NADA oficial é gerado: falha fechada, antes de qualquer trabalho.
  const assinador = await obterAssinador();
  if (!assinador) return resposta(500, { erro: "Assinatura dos documentos oficiais não configurada nesta função.", codigo: "ASSINATURA_NAO_CONFIGURADA" });
  const gerador = `edge:inventario-registrar-documento:${GERADOR_VERSAO}:gerado-no-servidor:${usuarioId}`;
  for (let tentativa = 1; tentativa <= TENTATIVAS_REVISAO; tentativa++) {
    const ds = await admin.rpc("inventario_dossie_oficial", { p_inventario_id: inventarioId, p_tipo: tipo, p_versao_gerador: GERADOR_VERSAO });
    if (ds.error) return resposta(409, { erro: ds.error.message, codigo: ds.error.hint ?? ds.error.code });
    const info = ds.data;
    if (info.hash_resultado !== hashResultado) return resposta(409, { erro: "Resultado congelado mudou durante a geração.", codigo: "RESULTADO_HASH_DIVERGENTE" });

    // idempotência: o mesmo dossiê, tipo e gerador já tem documento oficial vivo -> não gera outro
    if (info.existente) {
      return await confirmar(admin, info.existente.storage_path, info.existente.documento_id, {
        revisao: info.existente.revisao, repetida: true, sha256: info.existente.sha256, tamanho_bytes: Number(info.existente.tamanho_bytes), natureza: "OFICIAL_SERVIDOR",
      });
    }

    const revisao: number = info.proxima_revisao;
    // TODO o texto vem do BANCO (a Edge Function nunca recebe nem monta o dossiê). JSON e TXT são conferidos byte a byte no registro.
    // O texto vive só dentro de `gerarBytes`: ao retornar, a cópia em string fica inalcançável (memória: não há duas cópias do documento).
    const g = await gerarBytes(admin, inventarioId, tipo, revisao, hashResultado, info.dossie_sha256);
    if (g instanceof Response) return g;
    const { bytes, substituidos, textoSha } = g;
    if (bytes.length === 0 || bytes.length > LIMITE_BYTES) return resposta(413, { erro: "Documento gerado fora do limite permitido." });

    const sha = await sha256Hex(bytes);
    const caminho = `${inventarioId}/${tipo}/${sha}.${cfg.ext}`;
    // Assina SÓ o que esta função gerou do texto do banco (bytes exatos + dossiê + resultado + texto-fonte + campanha + tipo + revisão + kid).
    // Nunca há bytes do cliente aqui: para os tipos oficiais o corpo da requisição nem é lido.
    const assinatura = await assinador.assinar(montarMensagem({
      inventarioId, tipo, revisao, dossieSha256: info.dossie_sha256, resultadoHash: hashResultado, textoSha256: textoSha,
      documentoSha256: sha, tamanhoBytes: bytes.length, storagePath: caminho, gerador, kid: assinador.kid,
    }));
    const gravacao = await gravar(admin, caminho, bytes, cfg.mime);
    if (gravacao.erro) return resposta(502, { erro: "Falha ao gravar no Storage.", detalhe: gravacao.erro });

    const reg = await admin.rpc("registrar_documento_oficial_inventario", {
      p_inventario_id: inventarioId, p_tipo: tipo, p_storage_path: caminho, p_tamanho_bytes: bytes.length, p_sha256: sha,
      p_resultado_hash: hashResultado, p_dossie_sha256: info.dossie_sha256, p_revisao: revisao,
      p_gerador: gerador, p_assinatura_kid: assinador.kid, p_assinatura: assinatura,
    });
    if (reg.error) {
      if (gravacao.criou) await admin.storage.from(BUCKET).remove([caminho]); // só o que ESTA chamada criou e não foi registrado
      if (reg.error.hint === "REVISAO_DIVERGENTE" && tentativa < TENTATIVAS_REVISAO) continue; // corrida de revisão: regenera
      return resposta(409, { erro: reg.error.message, codigo: reg.error.hint ?? reg.error.code });
    }
    return await confirmar(admin, caminho, reg.data.documento_id, {
      revisao: reg.data.revisao, repetida: reg.data.repetida === true, sha256: sha, tamanho_bytes: bytes.length,
      natureza: "OFICIAL_SERVIDOR", ...(substituidos > 0 ? { caracteres_sem_glifo: substituidos } : {}),
    });
  }
  return resposta(409, { erro: "Não foi possível fixar a revisão do documento.", codigo: "REVISAO_DIVERGENTE" });
}
