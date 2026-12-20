from playwright.sync_api import sync_playwright
import os
HERE=os.path.dirname(os.path.abspath(__file__))
APP="file://"+os.path.abspath(os.path.join(HERE,"..","prototype","konspekthub.html"))
os.makedirs("out",exist_ok=True)
import pathlib, struct, zlib
pdf=b"%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj 2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj 3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF"
pathlib.Path("t1.pdf").write_bytes(pdf)
pathlib.Path("t2.pdf").write_bytes(pdf+b"\n%v2")
errs=[]
with sync_playwright() as p:
    b=p.chromium.launch(); pg=b.new_page(viewport={"width":1100,"height":780})
    pg.on("pageerror",lambda e:errs.append(str(e)))
    pg.goto(APP)
    pg.screenshot(path="out/s_catalog.png")
    pg.fill("#fq","python"); assert pg.locator(".card h3").count()==1
    pg.fill("#fq","")
    # profile (Anna)
    pg.click("[data-tab=profile]"); pg.screenshot(path="out/s_profile.png")
    # switch to Dmitry, upload twice
    pg.select_option("#who","u2"); pg.click("[data-tab=upload]")
    def up(path,title):
        pg.set_input_files("#uf",path); pg.fill("#ut",title); pg.fill("#us","Физика"); pg.fill("#up","Орлова Н. П."); pg.fill("#um","3 семестр"); pg.fill("#ug","лекции, экзамен"); pg.click("[data-act=up]"); pg.wait_for_timeout(300)
    up("t1.pdf","Электростатика")
    assert "опубликован" in pg.inner_text(".msg"), pg.inner_text("main")
    pg.click("[data-tab=upload]"); up("t1.pdf","Электростатика копия")
    txt=pg.inner_text(".msg"); print("2nd upload:",txt); assert "дубликат" in txt.lower()
    pg.screenshot(path="out/s_dup.png")
    pg.click("[data-tab=upload]"); up("t2.pdf","Другой файл")
    print("limit:",pg.inner_text(".msg")); assert "лимит" in pg.inner_text(".msg").lower()
    pg.screenshot(path="out/s_upload.png")
    # rate as Maria
    pg.select_option("#who","u3"); pg.click("[data-tab=catalog]")
    pg.locator("[data-act=open][data-id=n1]").click(); pg.click("#si span[data-s='5']"); pg.fill("#rc","Отлично"); pg.screenshot(path="out/s_rate.png"); pg.click("[data-act=rate]")
    print("rate:",pg.inner_text(".msg"))
    # report x3 -> hidden, moderator view
    pg.on("dialog",lambda d:d.accept("Плагиат: скопировано"))
    for u in ["u2","u3","u4"]:
        pg.select_option("#who",u); pg.click("[data-tab=catalog]"); pg.locator("[data-act=rep][data-id=n1]").click(); pg.wait_for_timeout(100)
    print("after 3 reports:",pg.inner_text(".msg"))
    pg.select_option("#who","u5"); pg.click("[data-tab=mod]"); pg.screenshot(path="out/s_mod.png")
    assert pg.locator("[data-act=res]").count()>=3
    b.close()
print("JS errors:",errs)
