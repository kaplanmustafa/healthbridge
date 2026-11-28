import { createAuthClient } from '@neon/auth';
const root=document.querySelector('main');
const cfg=JSON.parse(atob(root.dataset.config));
const auth=createAuthClient(cfg.issuer);
const $=id=>document.getElementById(id);
const status=message=>{$('status').textContent=message;};
const query=new URLSearchParams(location.search);
const fail=()=>status('İşlem tamamlanamadı. Bağlantıyı başlatan uygulamaya dönüp tekrar dene.');
async function resume() {
  const {data,error}=await auth.getSession();
  if(error)throw new Error('session');
  if(data?.user && data.user.emailVerified===true){
    status('Bağlantı onayına geçiliyor…');
    const result=await auth.oauth2.continue({selected:true});
    if(result.error)fail();
    return true;
  }
  if(data?.user){status('Bu test için e-posta doğrulaması gerekir.');return true;}
  return false;
}
async function signIn(){
  if(await resume())return;
  status('Doğrulanmış test hesabınla oturum aç.');
  $('submit').disabled=false;
  $('login').addEventListener('submit',async e=>{
    e.preventDefault();$('submit').disabled=true;
    try{
      const {data,error}=await auth.signIn.email({email:$('email').value,password:$('password').value});
      $('password').value='';
      if(error){status('Oturum açılamadı. Hesabını ve e-posta doğrulamanı kontrol et.');return;}
      if(data.redirect)return;
      if(!await resume())fail();
    }catch{fail();}finally{$('password').value='';$('submit').disabled=false;}
  });
}
async function consent(){
  const session=await auth.getSession();
  if(!session.data?.user?.emailVerified){status('Doğrulanmış bir test hesabıyla oturum açman gerekir.');return;}
  const {data:client,error}=await auth.oauth2.publicClient({query:{client_id:query.get('client_id')??''}});
  if(error||!client){fail();return;}
  const requested=query.get('resource');
  if(requested!==cfg.resource){status('İstenen veri kaynağı doğru değil. Bağlantıyı reddet.');$('deny').disabled=false;}else{$('allow').disabled=false;$('deny').disabled=false;status('Yalnızca sentetik test erişimini onayla.');}
  $('client').textContent=client.client_name||client.name||query.get('client_id')||'Bilinmiyor';
  const redirects=Array.isArray(client.redirect_uris)?client.redirect_uris:[];
  const hosts=redirects.map(r=>{try{return new URL(r).host;}catch{return 'Geçersiz adres';}});
  $('redirect').textContent=hosts.join(', ')||'Bilinmiyor';
  if(hosts.length&&hosts.every(h=>/^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/.test(h)))status('Yerel istemciye dönüş yapılacak. Sadece güvendiğin istemciye izin ver.');
  $('scope').textContent=query.get('scope')||'Belirtilmemiş';$('resource').textContent=requested||'Belirtilmemiş';$('request').hidden=false;
  for(const [id,accept] of [['allow',true],['deny',false]])$(id).addEventListener('click',async()=>{
    $('allow').disabled=true;$('deny').disabled=true;
    try{const result=await auth.oauth2.consent({accept});if(result.error)fail();}catch{fail();}
  });
}
(root.dataset.page==='consent'?consent():signIn()).catch(fail);
