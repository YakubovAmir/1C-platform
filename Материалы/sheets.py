from PIL import Image,ImageOps,ImageDraw
from pathlib import Path
root=Path(r'D:\Платформа\Материалы\images')
imgs=list(root.glob('*.png'))
for start in range(0,len(imgs),3):
 selected=imgs[start:start+3]; canvas=Image.new('RGB',(1500,800*len(selected)),'white'); dr=ImageDraw.Draw(canvas)
 for j,p in enumerate(selected):
  im=Image.open(p).convert('RGB');im.thumbnail((1480,760));canvas.paste(im,(10,j*800+30));dr.text((10,j*800+5),p.name,fill='black')
 canvas.save(root/f'sheet-{start//3}.jpg')
