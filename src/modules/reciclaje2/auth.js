import { Router } from "express";
import { AUTH_TTL_SECONDS, LOCAL_USERS } from "./config.js";
import { assertLocalConfig, authenticateLocal, issueToken, safePasswordEqual, userContext, authorizedCompanies, forbidden } from "./middleware/auth.js";
import { asyncHandler } from "./http.js";
const router=Router();
router.post("/login",asyncHandler(async(req,res)=>{assertLocalConfig();const email=String(req.body?.email??"").trim().toLowerCase();const user=LOCAL_USERS.find(x=>x.email.toLowerCase()===email);if(!user||!safePasswordEqual(req.body?.password,user.password)){const e=new Error("Email o contraseña incorrectos.");e.status=401;throw e;}const token=issueToken(user,undefined,undefined,AUTH_TTL_SECONDS);res.json({token,user:userContext(user,user.default_company_id)});}));
router.get("/me",authenticateLocal,(req,res)=>res.json({user:req.auth,company_id:req.auth.company_id}));
router.post('/contexto',authenticateLocal,asyncHandler(async(req,res)=>{
 assertLocalConfig();
 const user=LOCAL_USERS.find(u=>u.id===req.auth.id&&u.role===req.auth.role),company=req.body?.company_id;
 if(user?.role!=='admin'||!authorizedCompanies(user).some(c=>c.id===company))throw forbidden();
 res.json({token:issueToken(user,undefined,undefined,AUTH_TTL_SECONDS,company),user:userContext(user,company)});
}));
export default router;

