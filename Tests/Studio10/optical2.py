import sys,subprocess
ff=sys.argv[1]
def area(t):
 p=[(0,1),(.2,.25),(.5,1.9),(.8,.25),(1,1)]
 total=0
 for (a,y),(b,z) in zip(p,p[1:]):
    x=min(1,max(0,(t-a)/(b-a)))
    total+=(b-a)*(y*x+(z-y)*x**3*(1-.5*x))
 return total
f=subprocess.check_output([ff,'-v','error','-i','flow2.mov','-f','rawvideo','-pix_fmt','gray','-'])
errors=[]
for i in range(50):
 k=50*area(i/50)/area(1)
 if 21<=k<=27:continue
 r=f[(i*192+76)*320:(i*192+77)*320]
 actual=[x for x,v in enumerate(r) if v>=130]
 expected=40+5*min(k,49)
 if not actual: print('lost',i);continue
 middle=(min(actual)+max(actual))/2
 errors.append(abs(expected-middle))
 if i in [3,9,16,30,44]: print(i,expected,middle,len(actual))
print("mean center deviation", sum(errors)/len(errors),"worst",max(errors))
