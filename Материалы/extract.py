import zipfile, pathlib, json
src=pathlib.Path(r'C:\Users\ASUS\Downloads\Telegram Desktop\Михаил_Проходцев_Билеты_решенные_.zip')
root=pathlib.Path(r'D:\Платформа\Материалы\source')
root.mkdir(parents=True,exist_ok=True)
items=[]
with zipfile.ZipFile(src,metadata_encoding='cp866') as z:
 for i in z.infolist():
  dest=(root / i.filename).resolve()
  if not dest.is_relative_to(root.resolve()): raise ValueError(i.filename)
  if i.is_dir(): dest.mkdir(parents=True,exist_ok=True)
  else:
   dest.parent.mkdir(parents=True,exist_ok=True); dest.write_bytes(z.read(i))
   items.append({'path':str(dest),'size':i.file_size})
pathlib.Path(r'D:\Платформа\Материалы\inventory.json').write_text(json.dumps(items,ensure_ascii=False,indent=2),encoding='utf-8')
for x in items: print(x['path'],x['size'])
