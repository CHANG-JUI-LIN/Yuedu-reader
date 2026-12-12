import Foundation

/// The 字典規則 a fresh install starts with: Legado's own `defaultData/dictRules.json`, as
/// Legado ships it, less 哔哩 (a video search, not a dictionary). Read only while nothing has
/// been saved (`DictionaryRuleStore`); after that the list is the reader's.
enum DictionaryRuleDefaults {
    static let rules: [DictionaryRule] = {
        do {
            return try DictionaryRuleStore.decodeLegado(Data(json.utf8))
        } catch {
            AppLogger.error("⟐ dictionary: built-in rules unreadable", error: error)
            return []
        }
    }()

    private static let json = #"""
[
  {
    "name": "海词中文",
    "urlRule": "https://hanyu.dict.cn/{{key}}",
    "showRule": "@js:var jsoup = org.jsoup.Jsoup.parse(result)\njsoup.select(\"script,#header,#footer,#page-share,.mslide,.title,#dictHcBtn,#dictHcBtnTop,#dictHc,#dictHc,#dictHcSettingArea,#dictHcClosetip\").remove()\njsoup.select(\"#cy\").html()",
    "enabled": true,
    "sortNumber": 0
  },
  {
    "name": "海词英文",
    "urlRule": "https://apii.dict.cn/mini.php?q={{key}}",
    "showRule": "tag.body@all",
    "enabled": true,
    "sortNumber": 1
  },
  {
    "name": "有道",
    "urlRule": "https://m.youdao.com/translate,{\n\"method\": \"POST\",\n\"headers\": {\n    \"User-Agent\": \"{{java.getWebViewUA()}}\"\n  },\n\"body\": \"inputtext={{key}}&type=AUTO\"\n}",
    "showRule": "@js:\n//版本号:1.0.0\nlet j = org.jsoup.Jsoup.parse(result);\nlet yw = j.select('#inputText').text();\nlet fy = j.select('#translateResult').text();\nresult = '原文：<br>'+yw+'<br>翻译：<br>'+fy;",
    "enabled": true,
    "sortNumber": 2
  },
  {
    "name": "百度汉语",
    "urlRule": "data:;base64,{{java.base64Encode(key)}},{\"type\":\"bd\"}",
    "showRule": "@js:\n//版本号:1.0.3\n\nlet key = String(java.hexDecodeToString(result));\n\nlet url = `https://hanyuapp.baidu.com/dictapp/${key.length == 1 ? ('word/detail_getworddetail?wd=' + key) : ('swan/termdetail?wd=' + key)}&client=pc&lesson_from=xiaodu&${key.length == 1 ? ('smp_names=wordNewData1') : ('source_tag=2')}`;\n\ntry {\n    result = java.ajax(url+`,{\"headers\":{\"User-Agent\":\"${java.getWebViewUA()}\"}}`);\n    var aly = new JavaImporter(Packages.com.jayway.jsonpath);\n    with(aly) {\n        var rr = JsonPath.using(\n            Configuration.builder()\n            .options(Option.SUPPRESS_EXCEPTIONS).build()\n        ).parse(result);\n    }\n    let re = '';\n    let iV = rr.read('$.data.idiomVersion');\n    if (iV) {\n        //成语\n        let py = rr.read('$.data.pinyin');\n        let gs = rr.read('$.data.story[*]');\n        let df1 = rr.read('$.data.definitionInfo.definition');\n        let bb = rr.read('$.data.baobian');\n        let dm = rr.read('$.data.definitionInfo.detailMeans[*]');\n        dm = Array.from(dm).map(m => `${m.word}：${m.definition}`).join('<br>');\n        let cc = rr.read('$.data.chuChu[*]');\n        cc = Array.from(cc).map(m => `${m.citeOriginalText}--${m.dynasty!=''?(m.dynasty+'●'):''}${m.author!=''?(m.author+'●'):''}${m.source!=''?(m.source):''}${m.sourceChapter!=''?('-'+m.sourceChapter):''}`).join('<br>');\n        if (gs != '[]') gs = `<br><h3>成语故事</h3><br><p>${Array.from(gs).join('<br>')}</p>`;\n        else gs = '';\n        if (cc != '') cc = `<br><h3>出处</h3><br><p>${cc}</p>`;\n        re += `<br><h3>${py}</h3><br><h3>基本释义 ${bb!=''?('['+bb+']'):''}</h3><br><p>${df1}</p><br><p>${dm}</p>${gs}${cc}`;\n    } else {\n        let py = rr.read('$.data..comprehensiveDefinition[*].pinyin');\n        for (let i = 0; i < py.length; i++) {\n            re += `<br><h3>${py[i]}</h3>`;\n            let cx1 = rr.read('$.data..comprehensiveDefinition[' + i + '].basicDefinition[*]cixing');\n            let df1 = rr.read('$.data..comprehensiveDefinition[' + i + '].basicDefinition[*]definition');\n            for (let i = 0; i < df1.length; i++) {\n                if (!i) re += `<br><h3>基本释义</h3>`;\n                let ccx = Array.prototype.join.call(cx1[i], ',');\n                re += `<br><p>${(i + 1) + '、' + (ccx == '' ? '' : '[' + ccx + '] ') + df1[i]}</p>`;\n            }\n            let cx2 = rr.read('$.data..comprehensiveDefinition[' + i + '].detailDefinition[*]cixing');\n            let df2 = rr.read('$.data..comprehensiveDefinition[' + i + '].detailDefinition[*]definition');\n            for (let i = 0; i < df2.length; i++) {\n                if (!i) re += `<br><h3>详细释义</h3>`;\n                let ccx = Array.prototype.join.call(cx2[i], ',');\n                re += `<br><p>${(i + 1) + '、' + (ccx == '' ? '' : '[' + ccx + '] ') + df2[i]}</p>`;\n            }\n        }\n    }\n    let bd = '<br><br>百度汉语中没有这个词';\n    let xd = rr.read('$.data.baikeInfo..baikeMean');\n    if (xd != '[]') xd = `<br><b>${xd[0]}</b><br><br>`;\n    else xd = '';\n    if (re != '') re += '<br><br>';\n    if (re || xd) bd = re + xd;\n    `<h1><a href=\"https://hanyu.baidu.com/hanyu-page/term/detail?wd=${key}\">${key}</a>　</h1>${bd}`;\n\n} catch (e) {\n    \"出错啦：\" + e;\n}",
    "enabled": true,
    "sortNumber": 3
  }
]
"""#
}
