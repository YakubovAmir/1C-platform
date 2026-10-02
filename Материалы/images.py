from pathlib import Path
from docx import Document
from lxml import etree
import json
root=Path(r'D:\Платформа\Материалы')
p=next((root/'source').rglob('*.docx'));d=Document(p)
ns={'w':'http://schemas.openxmlformats.org/wordprocessingml/2006/main','a':'http://schemas.openxmlformats.org/drawingml/2006/main'}
out=root/'images';out.mkdir(exist_ok=True)
ctx='';items=[]
for n,para in enumerate(d.paragraphs):
 if para.text.strip():ctx=para.text.strip()
 for blip in para._p.findall('.//a:blip',ns):
  rid=blip.get('{http://schemas.openxmlformats.org/officeDocument/2006/relationships}embed')
  if not rid:continue
  part=d.part.related_parts[rid];name=f'p{n:04d}_{rid}'+Path(part.partname).suffix
  (out/name).write_bytes(part.blob);items.append({'image':name,'context':ctx})
(root/'image-index.json').write_text(json.dumps(items,ensure_ascii=False,indent=2),encoding='utf-8')
print('images',len(items))
try: import fitz; print('fitz available')
except ImportError: print('no fitz')
