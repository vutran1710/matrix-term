#version 300 es
precision highp float;uniform sampler2D uX,uY;uniform vec2 uR,uV;uniform float uM,uG;out vec4 o;
void main(){vec2 u=gl_FragCoord.xy/uR;
 if(uM<.5){vec3 c=vec3(0);for(int i=0;i<4;i++)c+=texture(uX,u+(vec2(i&1,i>>1)-.5)*uV).rgb*.25;o=vec4(c*smoothstep(.04,.6,max(c.r,max(c.g,c.b))),1);}
 else if(uM<1.5){vec3 c=texture(uX,u).rgb*.227;vec2 d=uV;
  c+=(texture(uX,u+d*1.385).rgb+texture(uX,u-d*1.385).rgb)*.316+(texture(uX,u+d*3.231).rgb+texture(uX,u-d*3.231).rgb)*.0703;o=vec4(c,1);}
 else o=vec4(texture(uX,u).rgb+texture(uY,u).rgb*uG,1);}
