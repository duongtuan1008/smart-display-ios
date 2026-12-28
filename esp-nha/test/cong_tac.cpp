// Thử cách đọc công tắc ngoài: dội phím, nút nhấn, công tắc gạt, tự nhận loại.
#undef NDEBUG
#include "../cong_tac.h"
#include <cstdio>
#include <cassert>
WallSwitch s; int64_t t=0; int hits;
int run(bool low,int ms){hits=0;for(int64_t e=t+ms;t<e;t+=20)hits+=s.update(low,t);return hits;}
int main(){
 assert(run(0,1000)==0);
 for(int i=0;i<3;i++){assert(run(1,200)==1);assert(run(0,500)==0);} assert(!s.toggle);
 assert(run(1,20)==0&&run(0,20)==0&&run(1,20)==0&&run(0,300)==0); // dội, nhiễu
 assert(run(1,6000)==1&&s.toggle); // gạt
 assert(run(0,3000)==1&&run(1,3000)==1&&run(0,900)==1);
 assert(run(1,300)==1&&run(0,500)==0&&!s.toggle&&run(1,300)==1); // đổi sang nút
 s=WallSwitch(); s.toggle=true; assert(run(1,9000)==0&&run(0,1000)==1); // khởi động khi đang gạt
 s=WallSwitch(); assert(run(1,9000)==0&&s.toggle&&run(0,1000)==1);
 puts("switch ok");}
