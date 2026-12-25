#version 300 es
precision highp float;precision highp int;
#define OV 3
#define AGH 11
uniform sampler2D uA;uniform highp sampler2D uD;
uniform vec2 uRes,uCell,uOrg,uGrid,uAS;uniform float uT,uRT,uRain,uIdle,uErrK,uClr,uDpr;
uniform int uNP;uniform vec4 uP[4],uS[4],uCH[4],uTr;uniform float uRR[4],uE[4],uDrip,uBind;uniform vec4 uK[12],uGW[3],uGS[3],uGX[3];uniform vec2 uZH;uniform float uRG;uniform sampler2D uL;uniform vec4 uZn[2];uniform vec2 uZt[2];uniform vec3 uPal[6];
out vec4 o;
const float KS=111.,KN=61.;
const vec3 HOT=vec3(.84,1.,.91);
float h1(float n){return fract(sin(n*127.1)*43758.5453);}
float h2(vec2 p){p=fract(p*vec2(.1031,.1030));p+=dot(p,p.yx+33.33);return fract((p.x+p.y)*p.x*7.13);}
float gl(float id,vec2 l){l=clamp(l,vec2(.5),uCell-.5);return texture(uA,(vec2(mod(id,16.),floor(id/16.))*uCell+l)/uAS).r;}
float kata(vec2 c,float rate){return KS+floor(h2(c+floor(uT*rate+h2(c)*9.)*17.3)*KN);}
int paneOf(vec2 c){for(int i=0;i<uNP;i++){vec4 p=uP[i];if(c.x>=p.x&&c.y>=p.y&&c.x<p.x+p.z&&c.y<p.y+p.w)return i;}return -1;}
float occ=0.;
vec4 cellAt(vec2 c,float row,vec2 l,float foc,int layer);
// layer 0: live state of the cell. 1: what the cell showed before its last change.
vec4 text(vec2 g,int layer){
  vec2 c=floor(g/uCell);if(c.x<0.||c.y<0.||c.x>=uGrid.x||c.y>=uGrid.y)return vec4(0);
  vec2 l=g-c*uCell;float row=c.y,foc=1.;int pi=paneOf(c);
  if(pi>=0){vec4 P=uP[pi];float y=g.y-P.y*uCell.y-uS[pi].x,r=floor(y/uCell.y);l.y=y-r*uCell.y;
    if(r>=P.w||r<-float(OV))return vec4(0);
    row=r>=0.?P.y+r:uGrid.y+float(pi*OV+OV)+r;foc=uS[pi].y;}
  return cellAt(c,row,l,foc,layer);
}
vec4 cellAt(vec2 c,float row,vec2 l,float foc,int layer){
  int RT=int(uGrid.y)+4*OV+3*AGH;
  vec4 A=texelFetch(uD,ivec2(int(c.x),int(row)),0);
  if(layer==1){if(A.z<.5)return vec4(0);occ=1.;float m=gl(A.z,l);return vec4(uPal[int(A.w)]*m*foc,m);}
  vec4 B=texelFetch(uD,ivec2(int(c.x),int(row)+RT),0);
  float t=uT-B.x,a=t/max(B.y,1e-4),r=h2(c+B.x);
  vec3 nc=uPal[int(A.y)],pc=uPal[int(A.w)];
  occ=max(occ,A.x>.5?1.:0.);
  float id=0.,k=1.;vec3 col=nc;
  if(B.z<.5){                       // typed: new glyph is up on the very first frame
    id=A.x;float heat=exp(-a*3.)*B.w;col=mix(nc,HOT,heat);
    if(id<.5){id=A.z;col=mix(pc,HOT,.3);k=B.w*exp(-a*7.);}
  }else if(a<0.){                   // waiting for its turn
    if(B.z>2.5)return vec4(0);id=A.z;col=pc;
  }else if(B.z<1.5||B.z>2.5){       // decode
    if(a<1.){id=(A.x>.5||A.z>.5)?kata(c+B.x,26.):0.;col=mix(HOT,nc,a*.8);k=A.x>.5?.55+.45*a:1.-a;}
    else{id=A.x;col=mix(nc,HOT,.8*exp(-(a-1.)*2.2));}
  }else{                            // rain front passes through
    float done=step(.3+.6*r,a);
    if(done>.5&&A.x>.5){id=A.x;col=mix(nc,HOT,.6*exp(-(a-.3)*2.));}
    else if(a<1.){id=kata(c,14.);float q=1.-a;col=mix(uPal[0],HOT,smoothstep(.16,.0,a));k=a<.1?1.:q*q*.8;}
  }
  if(id<.5||k<.004)return vec4(0);
  float m=gl(id,l)*k;return vec4(col*m*foc,m);
}
float has(vec2 c,int layer){return c.x<0.||c.y<0.||c.x>=uGrid.x||c.y>=uGrid.y?0.:step(.5,layer==1?texelFetch(uD,ivec2(c),0).z:texelFetch(uD,ivec2(c),0).x);}
// One light field over one glyph grid. x: brightness, y: head of a drop.
vec2 drops(vec2 c,float seed,float dens){
  float h=h1(c.x+seed),per=26.+44.*h1(c.x*1.7+seed),sp=8.+15.*h1(c.x*3.1+seed);
  float z=(uRT*sp-c.y)/per+h*7.,d=fract(z)*per;
  if(h2(vec2(c.x+seed,floor(z)))>dens)return vec2(0);
  return vec2(exp(-d/(5.+9.*h)),step(d,1.));
}
// Sparks inside a highlighted zone: about one character in four at a time.
float spark(vec2 c){float t=uT*1.7+h2(c+3.3)*9.;return h2(c+floor(t)*5.1)>.74?pow(sin(fract(t)*3.1416),1.4):0.;}
float rid(vec2 c,float seed){return KS+floor(h2(c+seed+floor(uRT*(1.+3.*h2(c))+h1(c.x+seed)*9.)*3.7)*KN);}
// Each keystroke lands from above, drips on below, and sends a ring through the grid.
vec2 keys(vec2 c,int pi){
  vec2 r=vec2(0);
  for(int i=0;i<12;i++){vec4 k=uK[i];if(k.z<0.||int(k.w)!=pi)continue;
    vec2 d=c-k.xy;float t=k.z;
    if(abs(d.x)<.5){float q=t*26.-d.y,f=exp(-t*2.4);
      if(d.y<0.)r.x=max(r.x,exp(d.y/5.)*exp(-t*5.));
      else if(d.y>0.&&q>0.)r=max(r,vec2(exp(-q/5.)*f,step(q,1.3)*f));}
    float w=abs(length(d*vec2(.55,1.))-t*20.);
    r.x=max(r.x,.5*(1.-smoothstep(.4,1.6,w))*exp(-t*5.)*step(.35,h2(c)));}
  return r*uDrip;
}
const vec3 bg=vec3(.006,.026,.019);
// The agent lives on the terminal grid: every part of it is a character, and the same rain falls through it.
// Robot cells show the very glyph the rain has there; they just stay lit.
vec3 agentWin(vec2 g,int i,float dn,float amt){
  vec4 W=uGW[i],G=uGS[i],X=uGX[i];vec2 gc=floor(g/uCell),f=g-gc*uCell,c=gc-W.xy;
  vec2 rc=gc+vec2(0,uNP>0?uRR[max(paneOf(gc),0)]:0.);
  vec3 key=mix(uPal[0],uPal[4],X.y),hot=mix(HOT,vec3(1.,.78,.74),X.y),col=bg;
  float gain=(.38+.62*amt*amt)*min(1.,amt*12.);vec2 rb=amt>.002?drops(rc,3.,dn):vec2(0);
  float h=h1(gc.x*1.3+float(i)*31.),per=11.+9.*h,q=fract((G.x*(6.+8.*h)-c.y)/per+h*5.)*per;   // extra fall, driven by the agent's work
  float own=exp(-q/3.)*step(.35,h),ohd=step(q,1.)*step(.35,h),lit=max(rb.x*gain,own*.45),head=max(rb.y*gain,ohd*.8);
  float rm=gl(rid(rc,3.),f);int row=int(uGrid.y)+4*OV+i*AGH+int(c.y);
  vec4 A=texelFetch(uD,ivec2(int(c.x),row),0);
  if(c.y<W.w-2.5){float ge=0.,gs=0.;                      // light spilling from the lit cells: eyes strong, shell soft
    for(int y=-1;y<=1;y++)for(int x=-3;x<=3;x++){vec2 n=c+vec2(x,y);if(n.x<1.||n.y<1.||n.x>W.z-2.||n.y>W.w-4.)continue;
      vec4 N=texelFetch(uD,ivec2(int(n.x),row+y),0);if(N.x<KS||(N.y>.5&&N.y<1.5))continue;
      vec2 d=(f-(vec2(x,y)+.5)*uCell)/uCell.y;float w=exp(-dot(d,d)*4.5);if(N.y>2.5&&N.y<3.5)ge+=w;else gs+=w;}
    float br=.85+.15*sin(uT*2.2)+G.w*.45*sin(uT*5.);       // it breathes, and beats when it needs you
    col+=(mix(uPal[0],uPal[4],X.y)*(gs*.055+ge*.15)+hot*ge*.035)*br;}
  if(A.x>=KS){float age=uT-texelFetch(uD,ivec2(int(c.x),row+int(uGrid.y)+4*OV+3*AGH),0).x;
    if(A.y>.5&&A.y<1.5)return col+key*rm*.10;             // inside of the head
    bool eye=A.y>2.5&&A.y<3.5;float fl=exp(-max(age,0.)*5.)*.6;
    return col+mix(eye?mix(uPal[3],vec3(1.,.74,.68),X.y):uPal[int(A.y)]*.92,mix(HOT,vec3(1.,.82,.78),X.y),clamp(max(eye?.75:0.,max(fl,max(lit*.4,head*.7))),0.,1.))*rm*(eye?1.6:1.15);}
  occ=0.;vec4 t=cellAt(c,float(row),f,1.,0);
  bool edge=c.x<.5||c.y<.5||c.x>W.z-1.5||c.y>W.w-1.5;
  if(occ>.5||t.a>0.){float pulse=edge?max(G.w*G.w*(.5+.5*sin(uT*5.)),X.z):0.;
    vec3 tc=edge?mix(t.rgb,mix(t.rgb,uPal[4]*t.a,X.y),1.):t.rgb;return col+mix(tc*(edge?1.35:1.),HOT*t.a,clamp(max(lit*.5,pulse),0.,1.));}
  if(c.y>W.w-3.5)rm*=.12;else rm*=.6;                     // keep the face, name and status readable
  return col+mix(key*lit,hot*max(lit,head),min(1.,head*1.2))*rm;
}
// The whole world at grid position g: text, rain, keystrokes and cursor. layer 1 is the tab being left.
vec3 shade(vec2 g,int layer){
  occ=0.;int pi=paneOf(floor(g/uCell));vec4 tx=text(g,layer);float boost=min(uTr.x,1.)*sin(clamp(uTr.y,0.,1.)*3.1416)*.5;
  if(layer==0&&pi>=0&&uS[pi].z>=0.){          // clear: old text lets go and falls, column by column
    float t=uS[pi].z,w=t-.38*h2(vec2(floor(g.x/uCell.x),3.));
    vec4 P=uP[pi];float dy=max(w,0.);dy=floor(dy*dy*P.w*2.3)*uCell.y;vec2 s=vec2(g.x,g.y-dy);
    if(s.y>=P.y*uCell.y){vec4 f=text(s,1);f.rgb=mix(f.rgb,HOT*f.a,clamp(w*1.6,0.,.55));tx+=f*(1.-smoothstep(.65,1.,t));}
    boost=max(boost,(1.-t)*.25);
  }
  tx*=1.-uIdle*.93;occ*=1.-uIdle;
  float amt=min(1.,max(uRain,uIdle)+boost),dn=.18+.62*amt;vec3 c=bg;
  float sl=pi>=0?uS[pi].x:0.;vec2 tg=g-vec2(0,sl),gc=floor(tg/uCell),gl0=tg-gc*uCell,rc=gc+vec2(0,pi>=0?uRR[pi]:0.),rb=amt>.002?drops(rc,3.,dn):vec2(0),kb=pi>=0?keys(rc,pi):vec2(0);
  if(pi>=0){vec2 cc=floor((uCH[pi].zw-vec2(0,sl))/uCell+.5),d=cc-gc;   // the cursor is the head of a standing stream
    if(abs(d.x)<.5&&d.y>0.)kb.x=max(kb.x,.5*uDrip*uS[pi].w*exp(-d.y/4.)*(.75+.25*sin(uT*5.+d.y*1.6)));}
  float gain=(.38+.62*amt*amt)*min(1.,amt*12.),far=amt>.002?drops(rc,71.,dn).x*.35:0.;  // fainter second fall, same grid and size
  // empty cell: the light shows a rain glyph. Text cell: the same light falls on the text.
  float free=(1.-occ)*(1.-min(1.,tx.a))*(1.-.8*max(has(gc-vec2(1,0),layer),has(gc+vec2(1,0),layer))*(1.-uIdle)),lit=max(rb.x,far)*gain+kb.x,head=max(rb.y*gain,kb.y);
  float pool=0.;
  if(uRG>0.&&amt>.002){               // random glow, prepared per cell in uL: rg soft halo, ba this cell's own charge and flare
    vec2 hl=texture(uL,vec2(gc.x+.5,tg.y/uCell.y)/uGrid).rg*2.;float fx=gl0.x/uCell.x-.5;vec4 own=gc.x>=0.&&gc.y>=0.&&gc.x<uGrid.x&&gc.y<uGrid.y?texelFetch(uL,ivec2(int(gc.x),int(gc.y)*2),0):vec4(0);
    float k=min(1.,amt*6.)*uRG;
    pool=min(1.3,hl.y*1.15+hl.x*.42)*k;                  // lights every letter it touches, rain and text alike
    c+=uPal[0]*(hl.x*.20+hl.y*.24)*exp(-fx*fx*9.)*k*(1.-.35*occ);
    lit=max(lit,max(pool,max(own.b*1.7,own.a*1.5)*k));head=max(head,max(smoothstep(.75,1.,own.b)*.8,smoothstep(.4,1.,own.a)*.9)*k);}
  for(int i=0;i<2;i++){               // a zone of cells lights up inside a blinking border. uZt: fill, border
    if(uZt[i].x<=.001)continue;vec2 hs=uZn[i].zw*uCell*.5,pad=uCell*vec2(2.,1.),q=abs(tg-uZn[i].xy*uCell-hs)-hs;
    float d=max(q.x,q.y),D=abs(max(q.x-pad.x,q.y-pad.y));bool in2=q.x<pad.x&&q.y<pad.y;
    if(d<0.){float z=uZt[i].x,fz=0.,cx=gl0.x/uCell.x-.5;   // characters burn, and random ones flare up and down their column
      for(int k=-2;k<=2;k++){float n=rc.y+float(k),dy=gl0.y/uCell.y-.5-float(k);fz+=spark(vec2(gc.x,n))*exp(-dy*dy*.7);}
      fz=min(fz,1.4);lit=max(lit,z*(.72+.75*fz));head=max(head,z*smoothstep(.3,.9,spark(rc)));pool=max(pool,z*(.3+.6*fz));
      c+=uPal[0]*z*(.05+.42*fz)*exp(-cx*cx*6.)*(1.-smoothstep(-.75*uCell.y,0.,q.y));}
    else if(in2)lit*=1.-.85*uZt[i].x;                     // clear gap between the characters and the border
    if(in2)c+=uPal[0]*uZt[i].x*.02;
    c+=uPal[0]*(.50*(1.-smoothstep(uDpr*.5,uDpr*.5+1.,D))+.07*exp(-D/(uCell.y*.2)))*uZt[i].y;}
  if(lit>.004)c+=mix(uPal[0]*lit,HOT*max(lit,head),min(1.,head*1.2))*gl(rid(rc,3.),gl0)*free;
  float L=clamp(max(rb.x*.75,rb.y)*uBind+kb.x+kb.y+pool*.7,0.,1.)*(1.-uIdle);
  tx.rgb=mix(tx.rgb*(1.-.24*uBind),HOT*tx.a,L*.8);
  c+=tx.rgb;
  if(layer==0)for(int i=0;i<uNP;i++){// cursor: a lit glyph that never settles, with a swept trail
    vec2 a=uCH[i].xy,b=uCH[i].zw,h=uCell*.5,d=b-a;float D=dot(d,d),k=D>.5?clamp(dot(g-h-a,d)/D,0.,1.):1.;
    vec2 q=abs(g-h-a-d*k)-h+vec2(0,uCell.y*.06);float m=1.-clamp(max(q.x,q.y)+.5,0.,1.);
    if(m<=0.)continue;m*=mix(.15,1.,k*k)*(1.-uIdle)*uS[i].w;
    vec2 l=g-b;float in1=step(0.,l.x)*step(l.x,uCell.x)*step(0.,l.y)*step(l.y,uCell.y)*(1.-occ);
    float gy=in1*gl(kata(gc,9.),l);
    vec3 solid=mix(HOT*vec3(.75,1.,.85),bg,min(1.,tx.a)),live=c+uPal[0]*.42+HOT*gy;
    c=mix(c,mix(solid,live,uDrip>0.?1.:0.),m);}
  return c;
}
void main(){
  vec2 g=vec2(gl_FragCoord.x,uRes.y-gl_FragCoord.y)-uOrg,g0=g;
  int pi=paneOf(floor(g/uCell));float e=pi>=0?uE[pi]:0.;
  if(e>.004){float band=floor(g.y/(uCell.y*(1.+floor(h1(floor(uT*22.))*3.))));float n=h2(vec2(band,floor(uT*34.)));
    if(n>.45)g.x+=floor((n-.72)*e*22.+.5)*uCell.x;}
  vec3 c;
  if(uTr.x>.5){                     // zoom: the cursor block opens into a glowing doorway, the next tab is inside it
    float k=clamp(uTr.y,0.,1.),z=1.-pow(1.-pow(k,1.25),2.6);
    int outer=1,inner=0;if(uTr.x>1.5){z=1.-z;outer=0;inner=1;}   // going back: the same move, reversed
    vec2 m=uRes*.5-uOrg,f=uTr.zw;float S=exp(z*log(uRes.y*1.12/uZH.y));
    vec2 P=mix(f,m,smoothstep(0.,.8,z)),q=g-P,H=vec2(mix(uZH.x/uZH.y,uRes.x/uRes.y,smoothstep(.05,.75,z)),1.)*uZH.y*S*.5;
    vec2 d2=abs(q)-H;float d=max(d2.x,d2.y),in1=clamp(.5-d,0.,1.);
    vec3 A=bg,B=bg;
    if(in1<1.)A=mix(bg,shade(f+q/S,outer),1.-.7*smoothstep(.2,.9,z));
    if(in1>0.)B=mix((uPal[0]*.75+HOT*.25)*(uZH.y>uCell.y*2.?.3:1.),shade(m+(g-mix(P,m,step(uRes.y*.5,H.y)))*max(1.,uRes.y*.5/H.y),inner),smoothstep(.22,.6,z));
    c=mix(A,B,in1);
    float out1=1.-smoothstep(.88,1.,z),lw=uDpr*(1.+2.5*z),gw=uCell.y*(.25+1.3*z);
    for(int i=0;i<3;i++){           // the frame, then two echoes already rushing past
      vec2 e2=abs(q)-H*(1.+float(i)*(.28+.5*z));float D=abs(length(max(e2,0.))+min(max(e2.x,e2.y),0.)),w=i==0?1.:(i==1?.34:.15)*smoothstep(.05,.3,z);
      c+=(HOT*(1.-smoothstep(lw*.5,lw*.5+1.,D))+uPal[0]*.7*exp(-D/gw))*w*out1;}
  }else c=shade(g,0);
  for(int i=0;i<3;i++){             // agent windows float above every tab, and appear cell by cell
    vec4 W=uGW[i],X=uGX[i];vec2 cc=floor(g0/uCell),q=cc-W.xy;
    if(W.z<1.||q.x<0.||q.y<0.||q.x>=W.z||q.y>=W.w)continue;
    if(h2(cc+7.)*.7+.3*q.y/W.w<min(X.x*1.02,X.w)){float amt=min(1.,max(uRain,uIdle));c=agentWin(g0,i,.18+.62*amt,amt);}}
  if(e>.004)c=mix(c,vec3(1.,.2,.16)*(dot(c,vec3(.4))+.05),min(1.,e*.85));
  o=vec4(c,1);
}
