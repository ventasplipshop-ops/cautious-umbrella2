import express from 'express';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import crypto from 'node:crypto';
import { pipeline } from 'node:stream/promises';

const router = express.Router();
const ROOT = path.resolve(process.env.DESCARGAS_DIR || '/home/edwin/descargas');
const TMP = path.join(ROOT, '.transferencias');
const PART = 20 * 1024 * 1024;
const MAX = Number(process.env.DESCARGAS_MAX_BYTES || 8589934592);
const secret = process.env.DESCARGAS_ADMIN_TOKEN;
const validName = (s) => typeof s === 'string' && s.length > 0 && s.length <= 180 && s !== '.' && s !== '..' && !/[\\/\x00-\x1f]/.test(s) && !s.startsWith('.');
const location = (name) => path.join(ROOT, name);
const sessionDir = (id) => path.join(TMP, id);
const isId = (id) => /^[a-f0-9]{32}$/.test(id);
const equal = (a, b) => { const x = Buffer.from(a || ''); const y = Buffer.from(b || ''); return x.length === y.length && crypto.timingSafeEqual(x, y); };
function admin(req, res, next) {
  if (!secret || !equal(req.get('x-clave-administracion'), secret)) return res.status(401).json({ error: 'Acceso no autorizado' });
  next();
}
async function initFolders() { await fsp.mkdir(ROOT, { recursive: true }); await fsp.mkdir(TMP, { recursive: true, mode: 0o700 }); }
async function metadata(id) { if (!isId(id)) throw Object.assign(new Error('Identificador inválido'), { status: 400 }); return JSON.parse(await fsp.readFile(path.join(sessionDir(id), 'meta.json'), 'utf8')); }
function fail(res, err) { if (err.code === 'ENOENT') return res.status(404).json({ error: 'No encontrado' }); console.error('[descargas]', err); return res.status(err.status || 500).json({ error: err.status ? err.message : 'Error interno' }); }

router.get('/archivos.gestion/listar', admin, async (_req, res) => {
  try { await initFolders(); const entries = await fsp.readdir(ROOT, { withFileTypes: true }); const files = await Promise.all(entries.filter(e => e.isFile() && validName(e.name)).map(async e => { const st = await fsp.stat(location(e.name)); return { nombre: e.name, tamano: st.size, modificado: st.mtime.toISOString() }; })); res.json({ archivos: files.sort((a,b) => a.nombre.localeCompare(b.nombre)) }); } catch(e) { fail(res,e); }
});

router.post('/archivos.gestion/subir/iniciar', admin, express.json({limit:'16kb'}), async (req,res) => {
  try {
    const { nombre, tamano, reemplazar = false } = req.body || {};
    if (!validName(nombre) || !Number.isSafeInteger(tamano) || tamano < 1 || tamano > MAX || typeof reemplazar !== 'boolean') return res.status(400).json({error:'Datos inválidos'});
    await initFolders();
    const existing = await fsp.stat(location(nombre)).catch(e => e.code === 'ENOENT' ? null : Promise.reject(e));
    if (existing && !reemplazar) return res.status(409).json({error:'El archivo ya existe. Usa Actualizar.'});
    const id = crypto.randomBytes(16).toString('hex'); await fsp.mkdir(sessionDir(id), { mode: 0o700 });
    const meta = { id, nombre, tamano, reemplazar, parte: PART, creado: Date.now() };
    await fsp.writeFile(path.join(sessionDir(id), 'meta.json'), JSON.stringify(meta), {flag:'wx'});
    res.status(201).json({ id, parte: PART, recibidos: [] });
  } catch(e) { fail(res,e); }
});

router.get('/archivos.gestion/subir/:id/estado', admin, async(req,res) => {
  try { const m = await metadata(req.params.id); const names = await fsp.readdir(sessionDir(m.id)); const recibidos = names.filter(n => /^parte-\d+$/.test(n)).map(n => Number(n.slice(6))).sort((a,b)=>a-b); res.json({ id:m.id, nombre:m.nombre, tamano:m.tamano, parte:m.parte, recibidos }); } catch(e) { fail(res,e); }
});

router.put('/archivos.gestion/subir/:id/parte/:numero', admin, async(req,res) => {
  let tmpPath;
  try {
    const m = await metadata(req.params.id); const n = Number(req.params.numero); const count = Math.ceil(m.tamano / PART);
    if (!Number.isSafeInteger(n) || n < 0 || n >= count) return res.status(400).json({error:'Parte inválida'});
    const expected = Math.min(PART, m.tamano - n * PART);
    if (req.headers['content-type']?.split(';')[0] !== 'application/octet-stream') return res.status(415).json({error:'Se requiere application/octet-stream'});
    const target = path.join(sessionDir(m.id), `parte-${n}`);
    const current = await fsp.stat(target).catch(e => e.code === 'ENOENT' ? null : Promise.reject(e));
    if (current?.size === expected) { req.resume(); return res.json({ok:true, numero:n, repetida:true}); }
    tmpPath = path.join(sessionDir(m.id), `temporal-${n}-${crypto.randomBytes(6).toString('hex')}`);
    let bytes = 0;
    const limit = new (await import('node:stream')).Transform({ transform(chunk, _, cb) { bytes += chunk.length; cb(bytes > expected ? new Error('Parte excede el límite') : null, chunk); } });
    await pipeline(req, limit, fs.createWriteStream(tmpPath, {flags:'wx'}));
    if (bytes !== expected) { await fsp.rm(tmpPath, {force:true}); return res.status(400).json({error:`Tamaño incorrecto: ${bytes}/${expected}`}); }
    await fsp.rename(tmpPath, target); tmpPath = undefined;
    res.json({ok:true, numero:n});
  } catch(e) { if (tmpPath) await fsp.rm(tmpPath,{force:true}).catch(()=>{}); fail(res,e); }
});

router.post('/archivos.gestion/subir/:id/completar', admin, async(req,res) => {
  let out;
  try {
    const m = await metadata(req.params.id); const count = Math.ceil(m.tamano/PART);
    for (let n=0;n<count;n++) { const st = await fsp.stat(path.join(sessionDir(m.id),`parte-${n}`)); if (st.size !== Math.min(PART,m.tamano-n*PART)) return res.status(409).json({error:`Parte ${n} incompleta`}); }
    out = path.join(ROOT, `.ensamblando-${m.id}`);
    const handle = await fsp.open(out, 'wx', 0o600);
    try { for(let n=0;n<count;n++) { const read = fs.createReadStream(path.join(sessionDir(m.id),`parte-${n}`)); for await(const chunk of read) await handle.writeFile(chunk); } await handle.sync(); } finally { await handle.close(); }
    const stat = await fsp.stat(out); if(stat.size !== m.tamano) throw new Error('Tamaño final incorrecto');
    const destination = location(m.nombre);
    if (!m.reemplazar && fs.existsSync(destination)) return res.status(409).json({error:'El destino ya existe'});
    await fsp.chmod(out, 0o644); await fsp.rename(out,destination); out=undefined;
    await fsp.rm(sessionDir(m.id),{recursive:true,force:true});
    res.json({ok:true,nombre:m.nombre,tamano:m.tamano});
  } catch(e) { fail(res,e); } finally { if(out) await fsp.rm(out,{force:true}).catch(()=>{}); }
});

router.get('/archivos.publicos/descargar/:nombre', async(req,res) => {
  try { const name = req.params.nombre; if (!validName(name)) return res.sendStatus(404); const file = location(name); const st = await fsp.stat(file); if (!st.isFile()) return res.sendStatus(404); res.download(file, name, err => { if(err && !res.headersSent) fail(res,err); }); } catch(e) { fail(res,e); }
});


/* ======================================================
   CAROL - LISTADO PUBLICO Y REGISTRO DE FRASES
   ====================================================== */

const CAROL_DIR = '/home/edwin/registros-carol';

/* ======================================================
   1. LISTAR ARCHIVOS PUBLICOS
   ====================================================== */

router.get('/archivos.publicos/listar', async (req, res) => {
  try {
    await initFolders();

    const entradas = await fsp.readdir(ROOT, {
      withFileTypes: true
    });

    const archivos = [];

    for (const entrada of entradas) {
      if (!entrada.isFile()) continue;
      if (!validName(entrada.name)) continue;

      // Nunca mostrar registros de Carol.
      if (/^carol\.\d+\.txt$/i.test(entrada.name)) {
        continue;
      }

      const info = await fsp.stat(location(entrada.name));

      archivos.push({
        nombre: entrada.name,
        tamano: info.size,
        modificado: info.mtime.toISOString()
      });
    }

    archivos.sort((a, b) =>
      a.nombre.localeCompare(b.nombre)
    );

    res.json({ archivos });

  } catch (error) {
    fail(res, error);
  }
});

/* ======================================================
   2. REGISTRAR CADA FRASE DE CAROL
   ====================================================== */

router.post(
  '/archivos.publicos/registrar.frase',
  express.json({ limit: '4kb' }),
  async (req, res) => {
    try {
      const frase = req.body?.frase;

      if (
        typeof frase !== 'string' ||
        !frase.trim() ||
        frase.length > 500
      ) {
        return res.status(400).json({
          error: 'Frase no válida'
        });
      }

      // Carpeta privada fuera del almacenamiento público.
      await fsp.mkdir(CAROL_DIR, {
        recursive: true,
        mode: 0o700
      });

      let numero = 1;

      while (numero <= 999999) {
        const nombre =
          `carol.${String(numero).padStart(3, '0')}.txt`;

        const destino = path.join(CAROL_DIR, nombre);

        let archivo;

        try {
          // wx evita sobrescribir registros anteriores.
          archivo = await fsp.open(destino, 'wx', 0o600);

        } catch (error) {
          if (error.code === 'EEXIST') {
            numero++;
            continue;
          }

          throw error;
        }

        try {
          const contenido = [
            'REGISTRO DE CAROL',
            '=========================',
            `Fecha: ${new Date().toISOString()}`,
            '',
            'Frase:',
            frase,
            ''
          ].join('\n');

          await archivo.writeFile(contenido, 'utf8');

        } finally {
          await archivo.close();
        }

        return res.status(201).json({
          guardado: true
        });
      }

      return res.status(507).json({
        error: 'Límite de registros alcanzado'
      });

    } catch (error) {
      fail(res, error);
    }
  }
);

/* ======================================================
   FIN DEL MODULO CAROL
   ====================================================== */


// Compatibility with earlier single-request uploads is intentionally omitted: use chunk endpoints.
export default router;
