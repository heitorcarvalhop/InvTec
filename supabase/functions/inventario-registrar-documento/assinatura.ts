// InvTec — assinatura dos documentos oficiais (RSASSA-PKCS1-v1_5 / SHA-256, WebCrypto).
//
// A chave PRIVADA existe SOMENTE no ambiente desta Edge Function (segredo INVTEC_ASSINATURA_CHAVE_PKCS8: DER PKCS#8 em base64).
// Nunca vai ao banco, ao repositório, ao Vault nem aos logs; é importada como NÃO extraível. O banco guarda só a chave PÚBLICA e
// verifica a assinatura (ver supabase/migrations/20261128100000_add_inventario_assinatura_chaves.sql).
//
// Esta função assina APENAS a mensagem montada a partir de bytes que a PRÓPRIA função gerou do texto do banco: nunca bytes
// recebidos do cliente. O formato da mensagem é idêntico a private.inventario_assinatura_mensagem (SQL); há teste de equivalência.

export interface CamposAssinatura {
  inventarioId: string;
  tipo: string;
  revisao: number;
  dossieSha256: string;
  resultadoHash: string;
  textoSha256: string;
  documentoSha256: string;
  tamanhoBytes: number;
  storagePath: string;
  gerador: string;
  kid: string;
}

const HEX64 = /^[0-9a-f]{64}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const KID = /^[a-z0-9][a-z0-9._-]{0,39}$/;

/** Mensagem canônica `invtec-doc-sig/v1` (UTF-8, cada linha termina em LF). Recusa qualquer campo que possa forjar linhas. */
export function montarMensagem(c: CamposAssinatura): Uint8Array {
  if (!UUID.test(c.inventarioId) || !/^[A-Z_]{1,40}$/.test(c.tipo) || !Number.isInteger(c.revisao) || c.revisao <= 0
    || !HEX64.test(c.dossieSha256) || !HEX64.test(c.resultadoHash) || !HEX64.test(c.textoSha256) || !HEX64.test(c.documentoSha256)
    || !Number.isInteger(c.tamanhoBytes) || c.tamanhoBytes <= 0 || !/^[A-Za-z0-9._/-]{1,300}$/.test(c.storagePath)
    || !/^[A-Za-z0-9._:-]{1,200}$/.test(c.gerador) || !KID.test(c.kid)) {
    throw new Error("Campos da assinatura inválidos.");
  }
  const t = "invtec-doc-sig/v1\n"
    + `inventario_id=${c.inventarioId}\n`
    + `tipo=${c.tipo}\n`
    + `revisao=${c.revisao}\n`
    + `dossie_sha256=${c.dossieSha256}\n`
    + `resultado_hash=${c.resultadoHash}\n`
    + `texto_sha256=${c.textoSha256}\n`
    + `documento_sha256=${c.documentoSha256}\n`
    + `tamanho_bytes=${c.tamanhoBytes}\n`
    + `storage_path=${c.storagePath}\n`
    + `gerador=${c.gerador}\n`
    + `kid=${c.kid}\n`;
  return new TextEncoder().encode(t);
}

export interface Assinador {
  kid: string;
  /** assina a mensagem e devolve a assinatura em hexadecimal minúsculo (512 caracteres = 256 bytes) */
  assinar(mensagem: Uint8Array): Promise<string>;
}

let cache: { chave: string; kid: string; assinador: Assinador } | null = null;

function base64ParaBytes(b64: string): Uint8Array {
  const bin = atob(b64.replace(/\s+/g, ""));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** Lê a chave do ambiente (a cada requisição, para permitir rotação sem reimplantar). Devolve null se não houver configuração válida. */
export async function obterAssinador(): Promise<Assinador | null> {
  const b64 = Deno.env.get("INVTEC_ASSINATURA_CHAVE_PKCS8") ?? "";
  const kid = Deno.env.get("INVTEC_ASSINATURA_KID") ?? "";
  if (!b64 || !KID.test(kid)) return null;
  if (cache && cache.chave === b64 && cache.kid === kid) return cache.assinador;
  try {
    const chave = await crypto.subtle.importKey("pkcs8", base64ParaBytes(b64), { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
    const alg = chave.algorithm as RsaHashedKeyAlgorithm;
    if (alg.modulusLength !== 2048) return null; // o banco só aceita RSA-2048/65537
    const assinador: Assinador = {
      kid,
      async assinar(mensagem: Uint8Array): Promise<string> {
        const sig = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", chave, mensagem));
        return Array.from(sig).map((b) => b.toString(16).padStart(2, "0")).join("");
      },
    };
    cache = { chave: b64, kid, assinador };
    return assinador;
  } catch {
    return null; // nunca registra o conteúdo do segredo nem o motivo detalhado
  }
}
