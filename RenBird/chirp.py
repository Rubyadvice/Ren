import wave,math,struct
from pathlib import Path
with wave.open(str(Path(__file__).parent/'Sources/RenBird/Resources/Chirp.wav'),'wb') as audio:
    audio.setparams((1,2,44100,0,'NONE','NONE'))
    for i in range(22050):
        t=i/44100
        x=t%0.26
        a=min(x/.14,1)
        phase=2*math.pi*((2050+300*(t>.26))*x+5700*x*x-22500*x**3)
        audio.writeframesraw(struct.pack('<h',int(4700*math.sin(math.pi*a)**2*(math.sin(phase)+.13*math.sin(2*phase)))))
