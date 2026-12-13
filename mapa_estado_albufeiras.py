# mapa_estado_albufeiras.py — simbologia, etiquetas e exportação do mapa do estado das albufeiras
# Correr na janela Python do ArcGIS Pro, com o mapa aberto:
#   exec(open(r"<pasta do projeto>\mapa_estado_albufeiras.py", encoding="utf-8").read())
import arcpy, os

aprx = arcpy.mp.ArcGISProject("CURRENT")
m = aprx.activeMap
lyr = next(l for l in m.listLayers() if l.isFeatureLayer and "mv_estado_albufeiras" in l.dataSource)
lyr.name = "Estado das albufeiras"

# --- fundo: só o Light Gray Base; desligar nomes do mapa base e a camada da rotura
for l in m.listLayers():
    if l.name.startswith("Light Gray Reference"):
        l.visible = False
    if "rotura" in (l.dataSource if l.supports("DATASOURCE") else ""):
        l.visible = False

# --- simbologia: 4 classes manuais, ColorBrewer Blues
# Esta camada vem de uma consulta ao PostGIS e o Pro não consegue calcular estatísticas sobre ela:
# o renderizador de cores graduadas fica sem classes e não desenha nada. Por isso a classe é calculada
# por uma expressão Arcade e a simbologia é de valores únicos (uma cor por classe), construída no CIM.
def rgb(c):
    o = arcpy.cim.CreateCIMObjectFromClassName("CIMRGBColor", "V3")
    o.values = c
    return o

def poligono(cor):
    fill = arcpy.cim.CreateCIMObjectFromClassName("CIMSolidFill", "V3")
    fill.enable = True
    fill.color = rgb(cor)
    linha = arcpy.cim.CreateCIMObjectFromClassName("CIMSolidStroke", "V3")
    linha.enable = True
    linha.width = 0.5
    linha.color = rgb([8, 48, 107, 100])
    s = arcpy.cim.CreateCIMObjectFromClassName("CIMPolygonSymbol", "V3")
    s.symbolLayers = [linha, fill]
    ref = arcpy.cim.CreateCIMObjectFromClassName("CIMSymbolReference", "V3")
    ref.symbol = s
    return ref

classes = [("< 60 %",  [198, 219, 239, 100]),
           ("60–75 %", [107, 174, 214, 100]),
           ("75–90 %", [33, 113, 181, 100]),
           ("> 90 %",  [8, 48, 107, 100])]
expr = ('var p = $feature.pct_envolvente_com_agua; '
        'When(p < 60, "< 60 %", p < 75, "60–75 %", p < 90, "75–90 %", "> 90 %")')

cim = lyr.getDefinition("V3")
rend = arcpy.cim.CreateCIMObjectFromClassName("CIMUniqueValueRenderer", "V3")
info = arcpy.cim.CreateCIMObjectFromClassName("CIMExpressionInfo", "V3")
info.title = "Envolvente com água"
info.expression = expr
info.returnType = "String"
rend.valueExpressionInfo = info
rend.fields = ["pct_envolvente_com_agua"]
rend.useDefaultSymbol = False
grupo = arcpy.cim.CreateCIMObjectFromClassName("CIMUniqueValueGroup", "V3")
grupo.heading = "Envolvente com água"
lista = []
for rot, cor in classes:
    v = arcpy.cim.CreateCIMObjectFromClassName("CIMUniqueValue", "V3")
    v.fieldValues = [rot]
    k = arcpy.cim.CreateCIMObjectFromClassName("CIMUniqueValueClass", "V3")
    k.label = rot
    k.values = [v]
    k.symbol = poligono(cor)
    k.visible = True
    lista.append(k)
grupo.classes = lista
rend.groups = [grupo]
cim.renderer = rend
lyr.setDefinition(cim)

# --- etiquetas (Arcade): nome, volume estimado (se existir) e % da envolvente com água
lc = lyr.listLabelClasses()[0]
lc.expressionEngine = "Arcade"
lc.expression = ('var v = IIf(IsEmpty($feature.volume_estimado_hm3), "", '
                 'Round($feature.volume_estimado_hm3, 0) + " hm³ · "); '
                 '$feature.nome + TextFormatting.NewLine + v + Round($feature.pct_envolvente_com_agua, 0) + "%"')
lyr.showLabels = True

# CIM: letra, halo branco e "nunca remover" (as 10 etiquetas aparecem sempre)
cim = lyr.getDefinition("V3")
for c in cim.labelClasses:
    ts = c.textSymbol.symbol
    ts.height = 10
    ts.fontFamilyName = "Tahoma"
    ts.symbol.symbolLayers[0].color.values = [51, 51, 51, 100]
    halo = arcpy.cim.CreateCIMObjectFromClassName("CIMPolygonSymbol", "V3")
    fill = arcpy.cim.CreateCIMObjectFromClassName("CIMSolidFill", "V3")
    fill.enable = True
    fill.color = arcpy.cim.CreateCIMObjectFromClassName("CIMRGBColor", "V3")
    fill.color.values = [255, 255, 255, 100]
    halo.symbolLayers = [fill]
    ts.haloSymbol = halo
    ts.haloSize = 1.5
    if c.maplexLabelPlacementProperties:
        c.maplexLabelPlacementProperties.neverRemoveLabel = True
        c.maplexLabelPlacementProperties.canPlaceLabelOutsidePolygon = True
        c.maplexLabelPlacementProperties.canStackLabel = False   # sem partir as linhas a meio
    if c.standardLabelPlacementProperties:
        c.standardLabelPlacementProperties.allowOverlappingLabels = True
lyr.setDefinition(cim)

# --- enquadramento e exportação (1400 x 2000 px, vertical)
mv = aprx.activeView
ext = arcpy.Describe(lyr).extent
ext = ext.projectAs(m.spatialReference) if ext.spatialReference.factoryCode != m.spatialReference.factoryCode else ext
dx, dy = ext.width * 0.25, ext.height * 0.08
mv.camera.setExtent(arcpy.Extent(ext.XMin - dx, ext.YMin - dy, ext.XMax + dx, ext.YMax + dy,
                                 spatial_reference=m.spatialReference))
saida = os.path.join(os.path.dirname(aprx.filePath), "docs", "estado_albufeiras.png")
mv.exportToPNG(saida, width=1400, height=2000, resolution=150)
print("Exportado:", saida, "| escala:", round(mv.camera.scale))
