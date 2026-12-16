import SwiftUI

let silhouettes = ["T恤","长袖T恤","背心","衬衫","针织衫","卫衣","毛衣","打底衫","羽绒服","手套","开衫","西装外套","夹克","风衣","大衣","西裤","休闲裤","牛仔裤","短裤","半身裙","乐福鞋","德比鞋","运动鞋","短靴","芭蕾鞋","托特包","腋下包","斜挎包","腰带","眼镜","项链","围巾","棒球帽","配饰"]
func silhouette(_ style: String, _ layer: String) -> String {
    func has(_ pattern: String) -> Bool {
        style.range(of: pattern, options: [.regularExpression,.caseInsensitive]) != nil
    }
    if layer == "accessory" {
        for (pattern,key) in [("手表|腕表","配饰"),("皮带|腰带","腰带"),("墨镜|太阳镜|眼镜","眼镜"),
                              ("帽","棒球帽"),("手套","手套"),("项链|吊坠|耳环|耳钉|手链|手镯|戒指|胸针","项链"),
                              ("围巾|丝巾|披肩","围巾")] where has(pattern) { return key }
        return "配饰"
    }
    if has("长袖|打底"), layer == "inner" || has("T恤"), style != "打底衫", !has("衬衫|背心|吊带|裤|裙|袜") {
        return "长袖T恤"
    }
    if silhouettes.contains(style) { return style }
    return ["outer":"夹克","mid":"针织衫","bottom":"西裤","shoes":"运动鞋","bag":"托特包"][layer] ?? "T恤"
}
struct Sketch: View {
    let style: String
    let layer: String
    var body: some View {
        Image("Garment" + String(silhouettes.firstIndex(of: silhouette(style,layer)) ?? 0))
            .resizable().scaledToFit()
    }
}
