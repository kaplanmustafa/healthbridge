import { createAuthClient } from '@neon/auth';
const root=document.querySelector('main');
const cfg=JSON.parse(atob(root.dataset.config));
const auth=createAuthClient(cfg.issuer);
const $=id=>document.getElementById(id);
const status=message=>{$('status').textContent=message;};
const query=new URLSearchParams(location.search);
const inOAuth=query.has('client_id')&&query.get('resource')===cfg.resource;
const fail=()=>status('İşlem tamamlanamadı. Bağlantıyı başlatan uygulamaya dönüp tekrar dene.');
let verificationEmail='';
function controls(disabled){for(const id of ['submit','signup','have-code'])$(id).disabled=disabled;}
function showVerification(email){
  verificationEmail=email;$('password').value='';$('login').hidden=true;$('verify').hidden=false;$('otp').focus();
  status('E-postana gelen 6 haneli doğrulama kodunu gir.');
}
async function resume(){
  const {data,error}=await auth.getSession();
  if(error)throw new Error('session');
  if(data?.user && data.user.emailVerified===true){
    $('login').hidden=true;$('verify').hidden=true;
    if(!inOAuth){$('signout').hidden=false;status('Test hesabın doğrulandı. ChatGPT üzerinden HealthBridge bağlantısını başlatabilirsin.');return true;}
    status('Bağlantı onayına geçiliyor…');
    const result=await auth.oauth2.continue({selected:true});if(result.error)fail();return true;
  }
  if(data?.user){showVerification(data.user.email);return true;}
  return false;
}
async function enter(signup){
  if(!$('login').reportValidity())return;
  const email=$('email').value.trim(),password=$('password').value;
  controls(true);
  try{
    const result=signup?await auth.signUp.email({email,password,name:'HealthBridge Test'}):await auth.signIn.email({email,password});
    $('password').value='';
    if(result.error){
      if(result.error.code==='EMAIL_NOT_VERIFIED'){showVerification(email);return;}
      status(signup?'Hesap oluşturulamadı. Bilgilerini kontrol et veya giriş yap.':'Oturum açılamadı. Bilgilerini kontrol et veya doğrulama kodunu gir.');return;
    }
    if(result.data?.redirect)return;
    if(signup){showVerification(email);return;}
    if(!await resume())fail();
  }catch{fail();}finally{$('password').value='';controls(false);}
}
async function signIn(){
  $('signout').addEventListener('click',async()=>{try{const r=await auth.signOut();if(r.error){fail();return;}location.reload();}catch{fail();}});
  $('login').addEventListener('submit',e=>{e.preventDefault();void enter(false);});
  $('signup').addEventListener('click',()=>void enter(true));
  $('have-code').addEventListener('click',()=>{if($('email').reportValidity())showVerification($('email').value.trim());});
  $('back').addEventListener('click',()=>{$('verify').hidden=true;$('otp').value='';$('login').hidden=false;controls(false);status('Doğrulanmış hesabınla giriş yap.');});
  $('verify').addEventListener('submit',async e=>{
    e.preventDefault();$('verify-submit').disabled=true;$('resend').disabled=true;
    try{const r=await auth.emailOtp.verifyEmail({email:verificationEmail,otp:$('otp').value});$('otp').value='';
      if(r.error){status('Kod yanlış veya süresi dolmuş. Tekrar dene.');return;}
      if(!await resume()){$('verify').hidden=true;$('login').hidden=false;controls(false);status('E-posta doğrulandı. Şimdi hesabınla giriş yap.');}
    }catch{fail();}finally{$('verify-submit').disabled=false;$('resend').disabled=false;}
  });
  $('resend').addEventListener('click',async()=>{
    $('resend').disabled=true;
    try{const r=await auth.emailOtp.sendVerificationOtp({email:verificationEmail,type:'email-verification'});status(r.error?'Kod gönderilemedi. Bir süre sonra tekrar dene.':'Yeni kod istenildi. E-postanı kontrol et.');}catch{fail();}finally{setTimeout(()=>$('resend').disabled=false,60000);}
  });
  if(await resume())return;
  status('Doğrulanmış test hesabınla oturum aç veya hesap oluştur.');controls(false);
}
async function consent(){
  const session=await auth.getSession();
  if(!session.data?.user?.emailVerified){status('Doğrulanmış bir test hesabıyla oturum açman gerekir.');return;}
  const {data:client,error}=await auth.oauth2.publicClient({query:{client_id:query.get('client_id')??''}});
  if(error||!client){fail();return;}
  const requested=query.get('resource');
  const scopes=(query.get('scope')||'').split(/\s+/);
  if(requested!==cfg.resource||!scopes.includes('openid')){status('İstenen veri kaynağı veya kapsam doğru değil. Bağlantıyı reddet.');$('deny').disabled=false;}else{$('allow').disabled=false;$('deny').disabled=false;status('Yalnızca sentetik test erişimini onayla.');}
  $('client').textContent=client.client_name||client.name||query.get('client_id')||'Bilinmiyor';
  const redirects=Array.isArray(client.redirect_uris)?client.redirect_uris:[];
  const hosts=redirects.map(r=>{try{return new URL(r).host;}catch{return 'Geçersiz adres';}});
  $('redirect').textContent=hosts.join(', ')||'Bilinmiyor';
  if(hosts.length&&hosts.every(h=>/^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/.test(h))&&!$('allow').disabled)status('Yerel istemciye dönüş yapılacak. Sadece güvendiğin istemciye izin ver.');
  $('scope').textContent=query.get('scope')||'Belirtilmemiş';$('resource').textContent=requested||'Belirtilmemiş';$('request').hidden=false;
  for(const [id,accept] of [['allow',true],['deny',false]])$(id).addEventListener('click',async()=>{
    $('allow').disabled=true;$('deny').disabled=true;
    try{const result=await auth.oauth2.consent({accept});if(result.error)fail();}catch{fail();}
  });
}
(root.dataset.page==='consent'?consent():signIn()).catch(fail);
