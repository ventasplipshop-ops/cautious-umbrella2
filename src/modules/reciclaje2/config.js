// Explicit opt-in. Existing installations retain their company and permissions.
export const MULTICOMPANY_ENABLED = process.env.RECICLAJE2_MULTICOMPANY_ENABLED === 'true';
export const COMPANY_ID = (process.env.RECICLAJE2_PRINCIPAL_COMPANY_ID ?? "11111111-1111-1111-1111-111111111111").trim().toLowerCase();
export const SUCURSAL_COMPANY_ID = MULTICOMPANY_ENABLED ? process.env.RECICLAJE2_SUCURSAL_COMPANY_ID?.trim().toLowerCase() : null;
export const COMPANIES = [{id:COMPANY_ID,nombre:process.env.RECICLAJE2_PRINCIPAL_COMPANY_NAME?.trim()||'Principal'},...(MULTICOMPANY_ENABLED?[{id:SUCURSAL_COMPANY_ID,nombre:process.env.RECICLAJE2_SUCURSAL_COMPANY_NAME?.trim()||'Sucursal'}]:[])];
function membership(prefix){
 const companies=(process.env[`${prefix}_COMPANY_IDS`]??COMPANY_ID).split(',').map(x=>x.trim().toLowerCase()).filter(Boolean);
 return {company_ids:[...new Set(companies)],default_company_id:process.env[`${prefix}_DEFAULT_COMPANY_ID`]?.trim().toLowerCase()??(companies.includes(COMPANY_ID)?COMPANY_ID:companies[0])};
}

// Los UUID deben conservarse estables en el entorno de cada instalación.
// Las contraseñas nunca se almacenan en este repositorio.
export const LOCAL_USERS = [
  {
    id: process.env.RECICLAJE2_ADMIN_ID,
    ...membership('RECICLAJE2_ADMIN'),
    email: process.env.RECICLAJE2_ADMIN_EMAIL ?? "admin@reciclaje.com",
    password: process.env.RECICLAJE2_ADMIN_PASSWORD,
    nombre: process.env.RECICLAJE2_ADMIN_NAME ?? "Administrador",
    role: "admin",
  },
  {
    id: process.env.RECICLAJE2_ADMIN2_ID,
    ...membership('RECICLAJE2_ADMIN2'),
    email: process.env.RECICLAJE2_ADMIN2_EMAIL ?? "admin2@reciclaje.com",
    password: process.env.RECICLAJE2_ADMIN2_PASSWORD,
    nombre: process.env.RECICLAJE2_ADMIN2_NAME ?? "Administrador",
    role: "admin",
  },
  {
    id: process.env.RECICLAJE2_COMPRADOR_ID,
    ...membership('RECICLAJE2_COMPRADOR'),
    email: process.env.RECICLAJE2_COMPRADOR_EMAIL ?? "comprador@reciclaje.com",
    password: process.env.RECICLAJE2_COMPRADOR_PASSWORD,
    nombre: process.env.RECICLAJE2_COMPRADOR_NAME ?? "Comprador",
    role: "comprador",
  },
    {
    id: process.env.RECICLAJE2_SUCURSAL_ID,
    ...membership('RECICLAJE2_SUCURSAL'),
    email: process.env.RECICLAJE2_SUCURSAL_EMAIL ?? "sucursal@reciclaje.com",
    password: process.env.RECICLAJE2_SUCURSAL_PASSWORD,
    nombre: process.env.RECICLAJE2_SUCURSAL_NAME ?? "sucursal",
    role: "sucursal",
  },
];

export const AUTH_SECRET = process.env.RECICLAJE2_AUTH_SECRET;
export const AUTH_TTL_SECONDS = Number(process.env.RECICLAJE2_AUTH_TTL_SECONDS ?? 28800);

