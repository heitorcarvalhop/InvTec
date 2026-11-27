// Shim de `@supabase/supabase-js` para executar o handler REAL da Edge Function
// `inventario-registrar-documento` contra o PostgreSQL local isolado.
//
// O QUE É REAL: o código do handler (index.ts, sem alteração), as RPCs SQL (as migrations
//   reais), o PostgreSQL local (papéis authenticated/service_role + claims de JWT).
// O QUE É SIMULADO: o PostgREST (RPC = SQL em transação com SET LOCAL ROLE), a validação de
//   JWT (token fictício `jwt:<uuid>`), o Storage (Map em memória + tabela storage.objects de
//   fixture) e o runtime Deno (Deno.serve/env). NADA disto é o Supabase real.
import pg from 'pg';

export const estado = {
  pool: null,
  objetos: new Map(), // "bucket/caminho" -> Uint8Array
  hooks: {},          // hooks[fn] = async (args) => {} executado UMA vez antes da próxima chamada de fn (simula corrida)
  hooks: {},          // hooks[fn] = async (args) => {} executado UMA vez antes da próxima chamada de fn (simula corrida)
  falhas: {},         // injeção de falhas: upload, upload_parcial, upload_fantasma, download_corrompe, download_erro
  chamadas: { rpc: [], upload: 0, download: 0, remove: 0 },
};

export function abrirPool() {
  estado.pool = new pg.Pool({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test', max: 6 });
  return estado.pool;
}
export async function fecharPool() { await estado.pool?.end(); }

function papelDe(key, authHeader) {
  if (key === 'SERVICE-KEY') return { role: 'service_role', sub: '' };
  const m = /^bearer\s+jwt:([0-9a-f-]{36})$/i.exec(authHeader ?? '');
  if (m) return { role: 'authenticated', sub: m[1] };
  return null; // JWT inválido (simulação do PostgREST: PGRST301)
}

export function createClient(_url, key, opts = {}) {
  const ident = papelDe(key, opts.global?.headers?.Authorization);
  return {
    async rpc(fn, args = {}) {
      estado.chamadas.rpc.push(fn);
      if (estado.hooks[fn]) { const h = estado.hooks[fn]; delete estado.hooks[fn]; await h(args); }
      if (estado.hooks[fn]) { const h = estado.hooks[fn]; delete estado.hooks[fn]; await h(args); }
      if (!ident) return { data: null, error: { message: 'JWT invalid (simulado)', code: 'PGRST301', hint: null } };
      const keys = Object.keys(args);
      const sql = `select public.${fn}(${keys.map((k, i) => `${k} => $${i + 1}`).join(', ')}) r`;
      const cl = await estado.pool.connect();
      let data = null, error = null;
      try {
        await cl.query('begin');
        await cl.query(`set local role ${ident.role}`);
        await cl.query(`select set_config('request.jwt.claim.sub', $1, true)`, [ident.sub]);
        await cl.query(`select set_config('request.jwt.claim.role', $1, true)`, [ident.role]);
        try { data = (await cl.query(sql, keys.map((k) => args[k]))).rows[0].r; }
        catch (e) { error = { message: e.message, code: e.code, hint: e.hint ?? null, details: e.detail ?? null }; }
        if (!error) await cl.query('reset role');
        await cl.query(error ? 'rollback' : 'commit');
      } finally { cl.release(); }
      return { data, error };
    },
    storage: {
      from(bucket) {
        return {
          async upload(path, bytes, o) {
            estado.chamadas.upload++;
            if (estado.falhas.upload) return { data: null, error: { message: estado.falhas.upload } };
            const k = `${bucket}/${path}`;
            if (estado.objetos.has(k)) return { data: null, error: { message: 'The resource already exists' } };
            let gravar = new Uint8Array(bytes);
            if (estado.falhas.upload_parcial) gravar = gravar.slice(0, Math.floor(gravar.length / 2)); // upload incompleto
            estado.objetos.set(k, gravar);
            if (!estado.falhas.upload_fantasma) {
              await estado.pool.query(
                `insert into storage.objects(bucket_id, name, metadata) values ($1, $2, jsonb_build_object('size', $3::bigint, 'mimetype', $4::text))`,
                [bucket, path, gravar.length, o?.contentType ?? null]);
            }
            return { data: { path }, error: null };
          },
          async download(path) {
            estado.chamadas.download++;
            if (estado.falhas.download_erro) return { data: null, error: { message: 'download falhou' } };
            const b = estado.objetos.get(`${bucket}/${path}`);
            if (!b) return { data: null, error: { message: 'Object not found' } };
            let saida = b;
            if (estado.falhas.download_corrompe) { saida = new Uint8Array(b); saida[saida.length - 1] ^= 0xff; } // bit-rot
            const ab = saida.buffer.slice(saida.byteOffset, saida.byteOffset + saida.byteLength);
            return { data: { arrayBuffer: async () => ab }, error: null };
          },
          async remove(paths) {
            estado.chamadas.remove++;
            for (const p of paths) {
              estado.objetos.delete(`${bucket}/${p}`);
              await estado.pool.query(`delete from storage.objects where bucket_id = $1 and name = $2`, [bucket, p]);
            }
            return { data: [], error: null };
          },
        };
      },
    },
  };
}
