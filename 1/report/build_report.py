#!/usr/bin/env python3
"""
Отчёт по практике, этап 1 (выполнение запросов), вариант 11.

Сборка:
    python build_report.py            # Олизко Степан Сергеевич, M4105

Имя файла формируется по требованию к сдаче:
    Фамилия_Имя_Отчество_<группа>_этап_1.pdf

Проверка запросов на базах (печатает SQL без оформления):
    python build_report.py --dump-sql pg   # блоки 1-6
    python build_report.py --dump-sql ch   # блоки 7-8
"""
import argparse
import re
from pathlib import Path
from xml.sax.saxutils import escape

from reportlab import rl_config
from reportlab.lib import colors
from reportlab.lib.enums import TA_LEFT
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import cm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (KeepTogether, Paragraph, Preformatted,
                                SimpleDocTemplate, Spacer, Table, TableStyle)

VARIANT = 11
STAGE = 1

# ---------------------------------------------------------------------------
# Содержимое. Тексты заданий — дословно из PDF «Практические задания N».
# Запросы — решения из tasks/variant-11-practice.sql (переносы строк
# выровнены под ширину страницы, сами токены не менялись).
# В пояснениях `...` превращается в моноширинный шрифт.
# ---------------------------------------------------------------------------
TASKS = [
    dict(
        block=1, num=9, db="pg",
        text="Составьте запрос, который выводит уникальный список стран из "
             "таблицы sales.store без повторений.",
        sql="""\
select distinct country from sales.store;""",
        note="Одна строка, `Germany`: все три магазина находятся в Германии.",
    ),
    dict(
        block=2, num=1, db="pg",
        text="Составьте запрос, который выводит из production.product productid, "
             "name, listprice и isactive только для активных товаров с ценой не "
             "ниже 500. Отсортируйте результат по listprice по убыванию.",
        sql="""\
SELECT pp.productid, pp.name, pp.listprice, pp.isactive
from production.product as pp
where pp.isactive = True and pp.listprice >= 500
ORDER BY pp.listprice DESC;""",
        note="0 строк: самая высокая цена товара в данных 8.99.",
    ),
    dict(
        block=3, num=10, db="pg",
        text="Составьте запрос, который находит товары без подкатегории, используя "
             "LEFT JOIN и проверку на NULL в таблице production.productsubcategory.",
        sql="""\
Select pp.productid, pp.name
from production.product as pp
left join production.productsubcategory as ps
       on pp.productsubcategoryid = ps.productsubcategoryid
where ps.productsubcategoryid is NULL;""",
        note="0 строк: `productsubcategoryid` задан как NOT NULL с внешним ключом, "
             "поэтому товаров без подкатегории в базе нет.",
    ),
    dict(
        block=4, num=14, db="pg",
        text="Составьте запрос, который группирует заказы по customerid, заменяя "
             "NULL на текст 'anonymous' через COALESCE. Выведите customer_group "
             "и order_cnt.",
        sql="""\
Select coalesce(ss.customerid::text, 'anonymous') as customer_group,
       count(*) as order_cnt
From sales.salesorderheader as ss
group by coalesce(ss.customerid::text, 'anonymous');""",
        note="25 строк: `anonymous` с 12 заказами и 24 клиента.",
    ),
    dict(
        block=5, num=7, db="pg",
        text="Составьте запрос, который выводит магазины, в которых были продажи. "
             "Используйте EXISTS и цепочку sales.store → sales.posterminal → "
             "sales.salesorderheader.",
        sql="""\
Select ss.storeid, ss.storename
from sales.store as ss
where EXISTS(select * from sales.posterminal as sp
             where sp.storeid=ss.storeid
               and EXISTS(select * from sales.salesorderheader as soh
                          where soh.posterminalid=sp.posterminalid));""",
        note="3 магазина: продажи были во всех.",
    ),
    dict(
        block=6, num=4, db="pg",
        text="Составьте запрос, который нумерует товары внутри каждой подкатегории "
             "по убыванию listprice с помощью ROW_NUMBER(). Выведите "
             "subcategory_name, productid, product_name, listprice и rn.",
        sql="""\
Select pps.name as subcategory_name, pp.productid,
       pp.name as product_name, pp.listprice,
       ROW_NUMBER() OVER (PARTITION BY pps.productsubcategoryid
                          ORDER BY pp.listprice desc, pp.productid) as rn
FROM production.productsubcategory as pps
JOIN production.product as pp
  on pps.productsubcategoryid = pp.productsubcategoryid
ORDER BY subcategory_name, rn;""",
        note="60 строк, в каждой из 15 подкатегорий нумерация начинается с 1.",
    ),
    dict(
        block=7, num=10, db="ch",
        text="Постройте запрос, который для каждого заказа пытается подобрать "
             "ближайший предыдущий снимок остатка по тому же магазину и товару. "
             "Необходимо вывести order_id, order_ts, store_id, product_id, "
             "snapshot_date, stock_on_hand. Используйте ASOF JOIN.",
        sql="""\
Select foi.order_id as order_id, fo.order_ts, fo.store_id as store_id,
       foi.product_id as product_id, fis.snapshot_date, fis.stock_on_hand
from fact_orders as fo
join fact_order_items as foi on foi.order_id = fo.order_id
asof left join fact_inventory_snapshots as fis
     on fis.store_id = fo.store_id
    and fis.product_id = foi.product_id
    and fis.snapshot_date <= fo.order_date
order by order_id, product_id;""",
        note="72 997 строк, по одной на каждую позицию заказа, для всех нашёлся "
             "снимок остатков.",
    ),
    dict(
        block=8, num=15, db="ch",
        text="Для каждого клиента определите, является ли текущий заказ "
             "максимальным по сумме для этого клиента. Выведите: customer_id, "
             "order_id, net_amount, max_customer_order, is_max_order. Используйте "
             "MAX() OVER (PARTITION BY customer_id) и вычисляемый признак.",
        sql="""\
Select fo.customer_id, fo.order_id, fo.net_amount,
       max(fo.net_amount) OVER (PARTITION BY fo.customer_id) as max_customer_order,
       fo.net_amount = max(fo.net_amount) OVER (PARTITION BY fo.customer_id)
           as is_max_order
from fact_orders as fo
order by fo.customer_id, fo.order_id;""",
        note="36 338 строк, по одной на заказ. У каждого из 3000 клиентов "
             "`is_max_order = 1` ровно у одного заказа.",
    ),
]

# ---------------------------------------------------------------------------
# Оформление
# ---------------------------------------------------------------------------
FONT_DIR = Path("/usr/share/fonts")
FONTS = {
    "Sans": "liberation-sans-fonts/LiberationSans-Regular.ttf",
    "Sans-Bold": "liberation-sans-fonts/LiberationSans-Bold.ttf",
    "Sans-Italic": "liberation-sans-fonts/LiberationSans-Italic.ttf",
    "Sans-BoldItalic": "liberation-sans-fonts/LiberationSans-BoldItalic.ttf",
    "Mono": "liberation-mono-fonts/LiberationMono-Regular.ttf",
}

INK = colors.HexColor("#1A1D21")
MUTED = colors.HexColor("#5B6470")
ACCENT = colors.HexColor("#1F3A5F")
CODE_BG = colors.HexColor("#F4F6F8")
RULE = colors.HexColor("#D5DAE0")


def register_fonts():
    for name, rel in FONTS.items():
        pdfmetrics.registerFont(TTFont(name, str(FONT_DIR / rel)))
    pdfmetrics.registerFontFamily(
        "Sans", normal="Sans", bold="Sans-Bold",
        italic="Sans-Italic", boldItalic="Sans-BoldItalic")
    # Начальный шрифт холста. Таблицы его не видят (reportlab.platypus.tables
    # запоминает базовый шрифт при импорте), поэтому у каждой таблицы ниже
    # FONTNAME задан явно — иначе в PDF попадает невстроенный Helvetica.
    rl_config.canvas_basefontname = "Sans"


def styles():
    base = dict(fontName="Sans", textColor=INK, alignment=TA_LEFT)

    def s(name, **kw):
        return ParagraphStyle(name, **{**base, **kw})

    return {
        "title": s("title", fontName="Sans-Bold", fontSize=18, leading=22,
                   spaceAfter=4),
        "subtitle": s("subtitle", fontSize=12.5, leading=16, textColor=MUTED,
                      spaceAfter=14),
        "meta": s("meta", fontSize=10.5, leading=14),
        "h": s("h", fontName="Sans-Bold", fontSize=13, leading=16,
               textColor=ACCENT, spaceBefore=4, spaceAfter=4),
        "label": s("label", fontName="Sans-Bold", fontSize=9.5, leading=12,
                   textColor=MUTED, spaceBefore=6, spaceAfter=3),
        "body": s("body", fontSize=10.5, leading=14.5),
        "code": s("code", fontName="Mono", fontSize=8.6, leading=11.4),
    }


def inline_code(text):
    """Экранирует текст и превращает `...` в моноширинный фрагмент."""
    parts = re.split(r"`([^`]+)`", text)
    out = []
    for i, part in enumerate(parts):
        if i % 2:
            out.append(f'<font name="Mono" size="9.2">{escape(part)}</font>')
        else:
            out.append(escape(part))
    return "".join(out)


def code_box(sql, st, width):
    block = Preformatted(sql, st["code"])
    t = Table([[block]], colWidths=[width])
    t.setStyle(TableStyle([
        ("FONTNAME", (0, 0), (-1, -1), "Sans"),
        ("BACKGROUND", (0, 0), (-1, -1), CODE_BG),
        ("BOX", (0, 0), (-1, -1), 0.6, RULE),
        ("LEFTPADDING", (0, 0), (-1, -1), 9),
        ("RIGHTPADDING", (0, 0), (-1, -1), 9),
        ("TOPPADDING", (0, 0), (-1, -1), 7),
        ("BOTTOMPADDING", (0, 0), (-1, -1), 7),
    ]))
    return t


def rule(width):
    t = Table([[""]], colWidths=[width], rowHeights=[1])
    t.setStyle(TableStyle([("LINEABOVE", (0, 0), (-1, -1), 0.6, RULE),
                           ("FONTNAME", (0, 0), (-1, -1), "Sans")]))
    return t


def build(fio, group, out_dir):
    register_fonts()
    st = styles()

    fname = "_".join(fio.split()) + f"_{group}_этап_{STAGE}.pdf"
    out_path = Path(out_dir) / fname

    margin = 2 * cm
    doc = SimpleDocTemplate(
        str(out_path), pagesize=A4,
        leftMargin=margin, rightMargin=margin,
        topMargin=1.8 * cm, bottomMargin=1.8 * cm,
        title=f"Отчёт по практике, этап {STAGE}, {fio}",
        author=fio, subject=f"Вариант {VARIANT}",
    )
    # Фрейм SimpleDocTemplate имеет внутренние отступы по 6pt с каждой
    # стороны; без их учёта таблицы шире текста и вылезают влево на 6pt.
    width = A4[0] - 2 * margin - 12

    story = [
        Paragraph("Отчёт по практике", st["title"]),
        Paragraph(f"Этап {STAGE}. Выполнение запросов", st["subtitle"]),
    ]

    meta = Table(
        [[Paragraph("Студент", st["meta"]), Paragraph(escape(fio), st["meta"])],
         [Paragraph("Группа", st["meta"]), Paragraph(escape(group), st["meta"])],
         [Paragraph("Вариант", st["meta"]), Paragraph(str(VARIANT), st["meta"])]],
        colWidths=[3.2 * cm, width - 3.2 * cm])
    meta.setStyle(TableStyle([
        ("FONTNAME", (0, 0), (-1, -1), "Sans"),
        ("TEXTCOLOR", (0, 0), (0, -1), MUTED),
        ("LEFTPADDING", (0, 0), (-1, -1), 0),
        ("TOPPADDING", (0, 0), (-1, -1), 1.5),
        ("BOTTOMPADDING", (0, 0), (-1, -1), 1.5),
    ]))
    story += [meta, Spacer(1, 18)]

    for i, t in enumerate(TASKS, 1):
        part = [
            rule(width), Spacer(1, 8),
            Paragraph(f"Задание {i}. Блок {t['block']}, задание {t['num']}", st["h"]),
            Paragraph("Текст задания", st["label"]),
            Paragraph(escape(t["text"]), st["body"]),
            Paragraph("Запрос", st["label"]),
            code_box(t["sql"], st, width),
            Paragraph("Пояснение", st["label"]),
            Paragraph(inline_code(t["note"]), st["body"]),
            Spacer(1, 14),
        ]
        story.append(KeepTogether(part))

    def footer(canvas, doc_):
        canvas.saveState()
        canvas.setFont("Sans", 8.5)
        canvas.setFillColor(MUTED)
        canvas.drawRightString(A4[0] - margin, 1.1 * cm, f"стр. {doc_.page}")
        canvas.restoreState()

    doc.build(story, onFirstPage=footer, onLaterPages=footer)
    return out_path


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--fio", default="Олизко Степан Сергеевич")
    ap.add_argument("--group", default="M4105")
    ap.add_argument("--out-dir", default=str(Path(__file__).resolve().parent))
    ap.add_argument("--dump-sql", choices=["pg", "ch"],
                    help="напечатать SQL заданий для этой СУБД и выйти")
    args = ap.parse_args()

    if args.dump_sql:
        print("\n\n".join(t["sql"] for t in TASKS if t["db"] == args.dump_sql))
        return

    print(build(args.fio, args.group, args.out_dir))


if __name__ == "__main__":
    main()
