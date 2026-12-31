// Envoi des notifications push (Web Push, RFC 8291 + VAPID RFC 8292), sans dépendance.
// Appelée uniquement par Supabase, avec le secret partagé. Variables Netlify :
// VAPID_PRIVATE_KEY et PUSH_SECRET.
import crypto from "node:crypto";

const SUPABASE_URL = "https://mfgtnjqcsynzdvtyngza.supabase.co";
const SUPABASE_KEY = "sb_publishable_KHsUicXFj8Ovd99L1IDB7Q_tXx5qsec"; // clé publique, déjà dans l'appli
const VAPID_PUBLIQUE = "BBILw8rhw0d7k5j1x5i3FmYrO-zOny6eUl-n4pU4vMzVwy3eKg-RDm9deMUSKyjN7hnVsDMdc655eDBxepwPeCk"; // clé publique, identique à celle de index.html
const HOTES = /^(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|([a-z0-9-]+\.)+push\.apple\.com|([a-z0-9-]+\.)+notify\.windows\.com)$/;
const b64 = b => Buffer.from(b).toString("base64url");
const un = s => Buffer.from(s, "base64url");

const TEXTES = {
  fr: { reponse: "Quelqu'un a répondu à votre proposition.", un: "Nouvelle proposition autour de vous.", n: n => `${n} nouvelles propositions autour de vous.` },
  en: { reponse: "Someone replied to your post.", un: "New post around you.", n: n => `${n} new posts around you.` },
  es: { reponse: "Alguien ha respondido a tu propuesta.", un: "Nueva propuesta cerca de ti.", n: n => `${n} nuevas propuestas cerca de ti.` },
  de: { reponse: "Jemand hat auf deinen Vorschlag geantwortet.", un: "Neuer Vorschlag in deiner Nähe.", n: n => `${n} neue Vorschläge in deiner Nähe.` },
  it: { reponse: "Qualcuno ha risposto alla tua proposta.", un: "Nuova proposta vicino a te.", n: n => `${n} nuove proposte vicino a te.` },
};
export function contenu(type, langue, n) {
  const t = TEXTES[langue] || TEXTES.fr;
  return type === "reponse" ? { title: "Dispo", body: t.reponse, tag: "reponse", url: "./#messages" }
    : { title: "Dispo", body: n > 1 ? t.n(n) : t.un, tag: "perimetre", url: "./#autour" };
}

export function chiffrer(texte, p256dh, auth, sel = crypto.randomBytes(16), prive = null) {
  const ecdh = crypto.createECDH("prime256v1");
  if (prive) ecdh.setPrivateKey(prive); else ecdh.generateKeys();
  const pub = ecdh.getPublicKey(), ua = un(p256dh);
  const hkdf = (s, ikm, info, l) => Buffer.from(crypto.hkdfSync("sha256", ikm, s, info, l));
  const ikm = hkdf(un(auth), ecdh.computeSecret(ua), Buffer.concat([Buffer.from("WebPush: info\0"), ua, pub]), 32);
  const c = crypto.createCipheriv("aes-128-gcm", hkdf(sel, ikm, "Content-Encoding: aes128gcm\0", 16), hkdf(sel, ikm, "Content-Encoding: nonce\0", 12));
  const corps = Buffer.concat([c.update(Buffer.concat([Buffer.from(texte), Buffer.from([2])])), c.final(), c.getAuthTag()]);
  const taille = Buffer.alloc(4); taille.writeUInt32BE(4096);
  return Buffer.concat([sel, taille, Buffer.from([pub.length]), pub, corps]);
}

export function vapid(origine, pub, priv, maintenant = Date.now()) {
  const p = un(pub);
  const key = crypto.createPrivateKey({ format: "jwk", key: { kty: "EC", crv: "P-256", x: b64(p.subarray(1, 33)), y: b64(p.subarray(33)), d: priv } });
  const j = b64(JSON.stringify({ typ: "JWT", alg: "ES256" })) + "." + b64(JSON.stringify({ aud: origine, exp: Math.floor(maintenant / 1000) + 43200, sub: "https://10po.netlify.app" }));
  return `vapid t=${j}.${b64(crypto.sign("sha256", Buffer.from(j), { key, dsaEncoding: "ieee-p1363" }))}, k=${pub}`;
}

const memeSecret = (a, b) => { const h = x => crypto.createHash("sha256").update(x).digest(); return !!a && !!b && crypto.timingSafeEqual(h(a), h(b)); };

export default async req => {
  const { VAPID_PRIVATE_KEY: priv, PUSH_SECRET: secret } = process.env, pub = VAPID_PUBLIQUE;
  if (req.method !== "POST") return new Response("Méthode refusée", { status: 405 });
  if (!memeSecret(req.headers.get("x-dispo-secret"), secret)) return new Response("Accès refusé", { status: 401 });
  if (!priv) return new Response("Clé VAPID manquante", { status: 500 });
  let d; try { d = await req.json(); } catch { return new Response("JSON invalide", { status: 400 }); }
  if (!["reponse", "perimetre"].includes(d?.type) || !Array.isArray(d.abonnements)) return new Response("Demande invalide", { status: 400 });

  const bilan = { envoyees: 0, expirees: 0, erreurs: 0 };
  await Promise.all(d.abonnements.slice(0, 50).map(async a => {
    try {
      const u = new URL(a.endpoint);
      if (u.protocol !== "https:" || !HOTES.test(u.hostname)) throw new Error("adresse refusée");
      const r = await fetch(u, { method: "POST", redirect: "error", signal: AbortSignal.timeout(6000),
        headers: { authorization: vapid(u.origin, pub, priv), "content-type": "application/octet-stream", "content-encoding": "aes128gcm",
          ttl: d.type === "reponse" ? "7200" : "1800", urgency: d.type === "reponse" ? "high" : "normal", topic: d.type },
        body: chiffrer(JSON.stringify(contenu(d.type, a.langue, Number(a.n) || 1)), a.p256dh, a.auth) });
      if (r.ok) bilan.envoyees++;
      else if (r.status === 404 || r.status === 410) {
        bilan.expirees++;
        await fetch(`${SUPABASE_URL}/rest/v1/rpc/push_expirer`, { method: "POST", signal: AbortSignal.timeout(2500),
          headers: { apikey: SUPABASE_KEY, "content-type": "application/json" }, body: JSON.stringify({ p_secret: secret, p_endpoint: a.endpoint }) });
      } else { bilan.erreurs++; console.error("push refusé", u.hostname, r.status); }
    } catch (e) { bilan.erreurs++; console.error("push échoué", e.message); }
  }));
  return Response.json(bilan);
};
