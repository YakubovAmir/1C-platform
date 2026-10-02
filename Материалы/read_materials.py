from pathlib import Path
import json
from pypdf import PdfReader
from docx import Document
root=Path(r'D:\Платформа\Материалы')
out=root/'text';out.mkdir(exist_ok=True)
index=[]
for n,p in enumerate((root/'source').rglob('*')):
 if p.suffix.lower()=='.pdf':
  r=PdfReader(p); text='\n'.join(f'\n--- PAGE {i+1} ---\n'+(pg.extract_text() or '') for i,pg in enumerate(r.pages)); pages=len(r.pages)
 elif p.suffix.lower()=='.docx':
  d=Document(p);text='\n'.join(x.text for x in d.paragraphs)+'\nTABLES\n'+'\n'.join('\n'.join(' | '.join(c.text for c in row.cells) for row in t.rows) for t in d.tables);pages=None
 else: continue
 name=f'{n:03d}.txt';(out/name).write_text(text,encoding='utf-8');index.append({'file':name,'source':str(p.relative_to(root/'source')),'pages':pages,'chars':len(text)})
(root/'text-index.json').write_text(json.dumps(index,ensure_ascii=False,indent=2),encoding='utf-8')
