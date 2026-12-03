// InvTec — Edge Function `inventario-registrar-documento` (Fase 6C.3).
//
// STATUS: ESCRITA LOCALMENTE. NÃO IMPLANTADA e NÃO TESTADA contra um projeto
// Supabase real. A homologação exige implantá-la em ambiente de TESTE.
//
// FLUXO CONFIÁVEL (o aplicativo nunca usa service_role):
//   1. Autentica o solicitante com o JWT dele (RPC `inventario_pode_registrar_documento`
//      — ADMIN/GESTOR com inventario.manage; campanha FINALIZADA/DEVOLVIDA/APROVADA).
//      O hash do resultado congelado vem DO BANCO, nunca do cliente.
//   2. Recebe os bytes (corpo da requisição) e VERIFICA que são um arquivo real do
//      tipo declarado e que carregam a marca do resultado congelado.
//   3. Calcula o SHA-256 AQUI (hash enviado pelo cliente não é prova de nada).
//   4. Grava no bucket privado `inventario-documentos` num caminho endereçado pelo
//      conteúdo (`<inventario>/<tipo>/<sha256>.<ext>`) SEM sobrescrever (upsert:false):
//      substituição silenciosa é impossível.
//   5. Registra via `registrar_documento_inventario` (service_role) — o banco confere
//      que o objeto existe com o tamanho informado e que o hash do resultado bate.
//   6. Baixa o objeto gravado, recalcula o SHA-256 e chama
//      `confirmar_integridade_documento_inventario`. Só então o documento é
//      "verificado" (aprovação e download exigem isso).
//
// Requisição: POST, corpo = bytes do arquivo.
//   Authorization: Bearer <JWT do usuário>
//   x-inventario-id: <uuid>
//   x-tipo: RELATORIO_GERAL | CADERNO_EVIDENCIAS | EXPORTACAO_DADOS | PACOTE_ANALISE
//
// Variáveis (injetadas pela plataforma): SUPABASE_URL, SUPABASE_ANON_KEY,
// SUPABASE_SERVICE_ROLE_KEY. A chave de serviço existe SOMENTE neste ambiente.

import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const BUCKET = "inventario-documentos";
const LIMITE_BYTES = 150 * 1024 * 1024;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const TIPOS: Record<string, { mime: string; ext: string }> = {
  RELATORIO_GERAL: { mime: "application/pdf", ext: "pdf" },
  CADERNO_EVIDENCIAS: { mime: "application/pdf", ext: "pdf" },
  EXPORTACAO_DADOS: { mime: "application/json", ext: "json" },
  PACOTE_ANALISE: { mime: "text/plain", ext: "txt" },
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

/** Verifica que os bytes são um arquivo REAL do tipo e ligado ao resultado congelado. */
export function verificarArquivo(tipo: string, bytes: Uint8Array, hashResultado: string): string | null {
  if (bytes.length === 0) return "Arquivo vazio.";
  if (bytes.length > LIMITE_BYTES) return "Arquivo acima do limite permitido.";
  const marca = `invtec-resultado:${hashResultado}`;
  if (TIPOS[tipo].mime === "application/pdf") {
    const cab = new TextDecoder("latin1").decode(bytes.slice(0, 8));
    if (!cab.startsWith("%PDF-")) return "O arquivo não é um PDF (cabeçalho ausente).";
    if (!contem(bytes, "%%EOF", Math.max(0, bytes.length - 2048))) return "PDF truncado (marcador de fim ausente).";
    if (!contem(bytes, marca)) return "O PDF não carrega a marca do resultado congelado deste inventário.";
    return null;
  }
  if (TIPOS[tipo].mime === "application/json") {
    try {
      const j = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
      if (j?.hash_resultado !== hashResultado) return "O JSON não corresponde ao resultado congelado.";
      return null;
    } catch {
      return "JSON inválido.";
    }
  }
  try {
    const t = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    return t.includes(hashResultado) ? null : "O texto não cita o hash do resultado congelado.";
  } catch {
    return "Texto não é UTF-8 válido.";
  }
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
  if (!UUID.test(inventarioId) || !(tipo in TIPOS)) return resposta(400, { erro: "Parâmetros inválidos." });

  // 1. autorização do solicitante, COM o JWT dele (RLS/permissões do banco valem)
  const usuario = createClient(url, anon, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
  const { data: pode, error: ePode } = await usuario.rpc("inventario_pode_registrar_documento", { p_inventario_id: inventarioId });
  if (ePode) {
    const status = ePode.code === "42501" ? 403 : ePode.code === "P0002" ? 404 : 409;
    return resposta(status, { erro: ePode.message, codigo: ePode.hint ?? ePode.code });
  }
  const hashResultado: string = pode.hash_resultado;

  // 2. bytes reais
  const declarado = Number(req.headers.get("content-length") ?? "0");
  if (declarado > LIMITE_BYTES) return resposta(413, { erro: "Arquivo acima do limite permitido." });
  const bytes = new Uint8Array(await req.arrayBuffer());
  const problema = verificarArquivo(tipo, bytes, hashResultado);
  if (problema) return resposta(422, { erro: problema, codigo: "ARQUIVO_INVALIDO" });

  // 3. SHA-256 calculado no backend
  const sha = await sha256Hex(bytes);
  const caminho = `${inventarioId}/${tipo}/${sha}.${TIPOS[tipo].ext}`;

  const admin = createClient(url, servico, { auth: { persistSession: false } });

  // 4. grava SEM sobrescrever (caminho endereçado pelo conteúdo)
  let criouAgora = true;
  const up = await admin.storage.from(BUCKET).upload(caminho, bytes, { contentType: TIPOS[tipo].mime, upsert: false });
  if (up.error) {
    const jaExiste = /already exists|Duplicate/i.test(up.error.message);
    if (!jaExiste) return resposta(502, { erro: "Falha ao gravar no Storage.", detalhe: up.error.message });
    criouAgora = false; // mesmo conteúdo já gravado: segue idempotente (verificado no passo 6)
  }

  // 5. registro (o banco confere objeto/tamanho e o hash do resultado)
  const reg = await admin.rpc("registrar_documento_inventario", {
    p_inventario_id: inventarioId,
    p_tipo: tipo,
    p_storage_path: caminho,
    p_tamanho_bytes: bytes.length,
    p_sha256: sha,
    p_resultado_hash: hashResultado,
    // Rótulo honesto: o conteúdo NÃO é regenerado no servidor (apenas integridade/marca/hash).
    p_gerador: `edge:inventario-registrar-documento:conteudo-nao-regenerado-no-servidor:${pode.usuario_id}`,
  });
  if (reg.error) {
    if (criouAgora) await admin.storage.from(BUCKET).remove([caminho]); // só o que ESTA chamada criou e não foi registrado
    return resposta(409, { erro: reg.error.message, codigo: reg.error.hint ?? reg.error.code });
  }
  const documentoId: string = reg.data.documento_id;

  // 6. segunda passagem: baixa o objeto GRAVADO e recalcula o hash
  const dl = await admin.storage.from(BUCKET).download(caminho);
  if (dl.error || !dl.data) {
    return resposta(502, { erro: "Documento registrado, mas não foi possível reverificar o arquivo.", documento_id: documentoId, confirmado: false });
  }
  const gravado = new Uint8Array(await dl.data.arrayBuffer());
  const shaGravado = await sha256Hex(gravado);
  const conf = await admin.rpc("confirmar_integridade_documento_inventario", { p_documento_id: documentoId, p_sha256_recalculado: shaGravado });
  if (conf.error) return resposta(502, { erro: conf.error.message, documento_id: documentoId, confirmado: false });
  return resposta(conf.data.confirmado ? 200 : 409, {
    documento_id: documentoId,
    revisao: reg.data.revisao,
    repetida: reg.data.repetida === true,
    sha256: sha,
    tamanho_bytes: bytes.length,
    confirmado: conf.data.confirmado === true,
    ...(conf.data.confirmado ? {} : { erro: "O arquivo gravado difere do enviado: integridade NÃO confirmada." }),
  });
});
