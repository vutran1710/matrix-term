#version 300 es
precision highp float;precision highp int;uniform float uT,uRT,uDn,uAsp;uniform int uNP;uniform vec4 uP[4];uniform float uRR[4];out vec4 o;
float h1(float n){return fract(sin(n*127.1)*43758.5453);}
float h2(vec2 p){p=fract(p*vec2(.1031,.1030));p+=dot(p,p.yx+33.33);return fract((p.x+p.y)*p.x*7.13);}
// Some drops carry a charge and glow, each with its own strength and flicker. y is continuous, so the light is smooth.
float charge(float x,float y,float dens){
  float h=h1(x+3.),per=26.+44.*h1(x*1.7+3.),sp=8.+15.*h1(x*3.1+3.),z=(uRT*sp-y)/per+h*7.,n=floor(z),d=fract(z)*per;
  if(h2(vec2(x+3.,n))>dens)return 0.;
  float r=h2(vec2(x*1.9+11.,n+5.));if(r<.62)return 0.;
  return (r-.45)*1.8*(.72+.28*sin(uT*(1.5+4.*h)+r*40.))*exp(-d/(3.5+6.*h))*smoothstep(0.,.8,d);
}
// Now and then a single character flares up by itself.
float flare(vec2 c){float t=uT*.36+h2(c)*13.;return h2(c+floor(t)*7.7)>.990?pow(sin(fract(t)*3.1416),2.):0.;}
void main(){
  vec2 q=vec2(gl_FragCoord.x-.5,gl_FragCoord.y*.5),gc=vec2(q.x,floor(q.y));float off=0.,halo=0.,fh=0.;
  for(int i=0;i<uNP;i++){vec4 p=uP[i];if(gc.x>=p.x&&gc.y>=p.y&&gc.x<p.x+p.z&&gc.y<p.y+p.w)off=uRR[i];}
  float y=q.y+off,cy=gc.y+off;
  // light runs up and down its own column, never sideways
  halo=charge(gc.x,y,uDn);
  for(int k=-7;k<=7;k++){float n=cy+float(k),dy=y-n-.5;fh+=flare(vec2(gc.x,n))*exp(-dy*dy*.085);}
  o=vec4(halo*.5,fh*.5,charge(gc.x,cy+.5,uDn),flare(vec2(gc.x,cy)));
}
