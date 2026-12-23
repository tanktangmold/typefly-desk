import AppKit
import ApplicationServices

/// A local query is bound to one window. Never infer a font from its pixels.
enum QuickRead {
    static func font(_ request:String)->Bool {
        let q=request.lowercased()
        guard q.count<=96,q.range(of:#"字体|字體|字号|字號|字型|几号字|幾號字|\bfont\b|フォント"#,options:.regularExpression) != nil else {return false}
        guard q.range(of:#"更改|改成|换为|调成|做一|生成|报告|制作|导入|发给|对比|查找字体文件|字体库|本机|电脑里|可用字体|英文怎么|列出|翻译|保存|改为|改成|修改|换成|替换|调整|统一|设为|设置|调大|放大|缩小|放到|变成|加粗|下载|安装|创建|推荐|颜色|保存|导出|整理|复制|然后|接着|所有|全部|每一|全文|整份|每页|搜索|网上|电脑上|系统里|如何|怎么|不要|别查|change|set |replace|install|download|list |how |all |変更|設定"#,options:.regularExpression)==nil else {return false}
        return q.range(of:#"查|看|什么|哪|多少|几号|告诉|识别|确认|辨认|读取|显示|幾號|什麼|查看|查询|what|which|identify|check|show|何|確認|[?？]"#,options:.regularExpression) != nil ||
            ["字体","字号","字体大小","字体和字号","font","font size"].contains(q)
    }
    static func simple(_ q:String)->Bool {
        guard q.count<=48,q.range(of:#"然后|接着|并且|再把|修改|打开|安装|下载|发送|上传|整理|导出|制作|所有|全部|批量|删除|保存|搜索|联网|总结|比较|每个|清单"#,options:.regularExpression)==nil else {return false}
        return q.range(of:#"^(?:小飞[，, ]*)?(?:请|帮我|请帮我)?(?:查看|查一下|看看|告诉我|查询|读取)?.{0,18}(?:文件大小|分辨率|当前页码|当前版本|版本号|图片尺寸|当前时间|行距|字数|页数|缩放比例)(?:是?多少|是什么|是几|一下)?[。？?！! ]*$"#,options:.regularExpression) != nil
    }
    static func quote(_ q:String)->String? {
        guard let r=q.range(of:#"[“「『\"]([^”」』\"\n]{1,80})[”」』\"]"#,options:.regularExpression) else {return nil}
        return String(q[r].dropFirst().dropLast())
    }
    struct Face:Hashable {
        let family:String
        let points:Double
        var description:String {family+" · "+String(format:"%g",points)+" pt"}
    }
    static func faces(_ text:NSAttributedString)->[Face]? {
        guard text.length>0,text.length<=4096 else {return nil}
        var list=[Face](),missing=false
        text.enumerateAttributes(in:NSRange(location:0,length:text.length)) { attrs,_,stop in
            var face:Face?
            if let d=attrs[.accessibilityFont] as? NSDictionary,
               let name=(d["AXFontFamily"] ?? d["AXFontName"]) as? String,let size=d["AXFontSize"] as? NSNumber {
                face=Face(family:name,points:size.doubleValue)
            } else if let f=attrs[.font] as? NSFont {
                face=Face(family:f.familyName ?? f.fontName,points:f.pointSize)
            }
            guard let face,!face.family.isEmpty,face.points.isFinite,face.points>0 else {missing=true;stop.pointee=true;return}
            if !list.contains(face) {list.append(face)}
        }
        return missing || list.isEmpty ? nil:list
    }
    static func read(_ e:AXUIElement,_ range:CFRange)->[Face]? {
        var r=range
        guard r.location>=0,r.length>0,r.length<=4096,let value=AXValueCreate(.cfRange,&r) else {return nil}
        var raw:CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(e,kAXAttributedStringForRangeParameterizedAttribute as CFString,value,&raw) == .success,
              let text=raw as? NSAttributedString,text.length==r.length else {return nil}
        return faces(text)
    }
    static func toolbar(_ fields:[(String,String)])->Face? {
        var names=Set<String>(),sizes=Set<Double>()
        for (key,v) in fields {
            let k=key.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            let value=v.trimmingCharacters(in:.whitespacesAndNewlines)
            if ["字体","字體","字体名称","字型","font","font name","フォント"].contains(k),!value.isEmpty,value.count<100 {names.insert(value)}
            if ["字号","字號","字体大小","字型大小","font size","フォント サイズ","フォントサイズ"].contains(k),
               let d=Double(value.lowercased().replacingOccurrences(of:"pt",with:"").trimmingCharacters(in:.whitespaces)),d.isFinite,d>0 {sizes.insert(d)}
        }
        guard names.count==1,sizes.count==1,let n=names.first,let d=sizes.first else {return nil}
        return Face(family:n,points:d)
    }
    static func readWindow(_ w:TaskWindow,_ query:String)->String? {
        guard let root=AX.window(w),let frame=AX.frame(root),FilePanel.layer(w)==nil else {return nil}
        let app=AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app,0.25)
        guard let fw=AX.element(app,kAXFocusedWindowAttribute),AX.isTask(fw,w) else {return nil}
        let named=quote(query)
        func report(_ list:[Face],_ source:String)->String {
            let values=list.prefix(5).map(\.description).joined(separator:"、")
            return source+"使用"+(list.count>1 ? "多种格式，":"")+values+(list.count>5 ? " 等。":"。")
        }
        if let e=AX.element(app,kAXFocusedUIElementAttribute),AX.subrole(e) != "AXSecureTextField",
           let value=AX.attr(e,kAXSelectedTextRangeAttribute),CFGetTypeID(value)==AXValueGetTypeID() {
            var r=CFRange()
            if AXValueGetValue(value as! AXValue,.cfRange,&r),r.length>0,
               named==nil || AX.string(e,kAXSelectedTextAttribute)==named,
               let list=read(e,r) {return report(list,"选中文字")}
        }
        guard !Task.isCancelled else {return nil}
        let items=AX.collect(in:root,frame:frame)
        var fields=[(String,String)]()
        var matches=[(AXUIElement,CFRange)]()
        let sample=["任意","随便","任选","任何一"].contains(where:query.contains)
        let deadline=ProcessInfo.processInfo.systemUptime+0.7
        for item in items {
            guard ProcessInfo.processInfo.systemUptime<deadline,!Task.isCancelled else {return nil}
            guard let e=item.element,item.kind != "password box",AX.subrole(e) != "AXSecureTextField" else {continue}
            if item.isInput,AX.bool(e,kAXEnabledAttribute) != false,let v=AX.string(e,kAXValueAttribute) {
                fields.append((item.name,v))
                fields.append((item.label,v))
                fields.append((AX.string(e,kAXDescriptionAttribute) ?? "",v))
            }
            if sample,named==nil,["AXStaticText","AXTextArea"].contains(item.role),
               item.frame.midY>frame.minY+150,item.frame.midX>frame.minX+frame.width*0.20,
               let v=AX.string(e,kAXValueAttribute),!v.isEmpty,
               let list=read(e,CFRange(location:0,length:(v as NSString).length)) {
                return report(list,"窗口中一处可见文字样本")
            }
            if let named,["AXStaticText","AXTextArea"].contains(item.role),
               let v=AX.string(e,kAXValueAttribute),v==named {
                matches.append((e,CFRange(location:0,length:(v as NSString).length)))
            }
        }
        if named != nil {
            guard matches.count==1,let (e,r)=matches.first,let list=read(e,r) else {return nil}
            return report(list,"指定文字")
        }
        if query.contains("标题") || query.contains("正文") || query.contains("第") {return nil}
        guard let face=toolbar(fields) else {return nil}
        return "当前工具栏显示 "+face.description+"。"
    }
    static func test() {
        for q in ["帮我查一下这段文字是什么字体，字号多大？","查询字体","查字体","What font is this?","看看「标题」的字体"] {precondition(font(q))}
        for q in ["把字体改成宋体","查询字体然后改成12号","如何安装字体","查一下所有字体","不要查字体","看看图片尺寸"] {precondition(!font(q))}
        precondition(simple("查询图片尺寸") && !simple("查询图片尺寸然后修改"))
        precondition(quote("看看「标题」的字体")=="标题")
        let text=NSMutableAttributedString(string:"Ab",attributes:[.accessibilityFont:["AXFontFamily":"Example","AXFontSize":24]])
        precondition(faces(text)?.first==Face(family:"Example",points:24))
        text.addAttribute(.accessibilityFont,value:["AXFontName":"Other","AXFontSize":12],range:NSRange(location:1,length:1))
        precondition(faces(text)?.count==2)
        precondition(faces(NSAttributedString(string:"unknown"))==nil)
        precondition(toolbar([("Font","Example"),("字号","18 pt")])==Face(family:"Example",points:18))
        precondition(toolbar([("字体","Example"),("字号","18"),("字号","12")])==nil)
        print("PASS local font intents, mixed formatting, unknown attributes, conflicting fields and query classification")
    }
}
