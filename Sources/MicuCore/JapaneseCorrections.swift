// SPDX-License-Identifier: MIT

import Foundation

/// All matches refer to the *same* pre-edit string. A correction must never
/// trigger another correction, override a dictionary entry or rewrite a quote.
enum JapaneseCorrections {
    private struct Rule {
        let pattern: NSRegularExpression?
        let replacement: String

        /// Only capture group 1 is edited. Everything else is contextual evidence.
        init(_ pattern: String, _ replacement: String) {
            self.pattern = try? NSRegularExpression(pattern: pattern)
            self.replacement = replacement
        }
    }

    // Require context on both sides of each likely recognition error.
    // Do not put bare homophones, names, quantities or free-form rewrites here.
    private static let rules: [Rule] = [
        Rule(#"(?:認識|音声入力|文字起こし|翻訳|変換|検出|予測|測定|検索|読み取り|聞き取り|解析|判定|計測)の?(制度)(?=を(?:上げ|高め|向上)|が(?:高|低|上が|落ち)|の向上)"#, "精度"),
        Rule(#"(?:メールに|ファイルを|資料を|画像を|書類を|写真を)(天賦|天ぷ|添ぷ)(?=し[てたまな]|する)"#, "添付"),
        Rule(#"(?:メール|メッセージ|お問い合わせ|問い合わせ|連絡)に(?:ご)?(変身|返心)(?=し[てたまな]|する|をお願)"#, "返信"),
        Rule(#"(?:日程|開始時刻|開始時間|集合時間|予約時間)を(?:午前|午後)?\d{1,2}時(?:\d{1,2}分|半)?に(偏光|偏向)(?=し[てたまな]|する)"#, "変更"),
        Rule(#"(?:日程|日取り|スケジュール|開始時間|時間帯|音量|明るさ)を(?:再)?(調製)(?=し[てたまな]|する)"#, "調整"),
        Rule(#"(?:文章|テキスト|原稿|入力文|日本語|文字列|コード|データ)を(?:自動で|読みやすく|自然な日本語に)?(成形|整型)(?=し[てたまな]|する)"#, "整形"),
        Rule(#"(?:段落|文末|句読点|行末)(?:の|で|と|や|に|、)(開業)(?=を(?:入れ|整え|追加|削除)|し[てたま]|する)"#, "改行"),
        Rule(#"(?:申請書|契約書|書類)に(?:署名|記入)して、?(辺送)(?=し[てたまな]|する)"#, "返送"),
        Rule(#"(?:文章|テキスト|原稿|文書|メール|本文)の(ご自脱字|誤字だつじ|ごじ脱字|五字脱字)(?=[をがはのも])"#, "誤字脱字"),
        Rule(#"(?:誤字脱字|ご自脱字|ごじ脱字|句読点)を(?:修正して|直して|整えて)ください。[ 　]?(?:それから|それと)、?(開業)(?=もお願い|を入れて)"#, "改行"),
        Rule(#"(?:文章|テキスト|段落|本文)の(開業)(?=と句読点を(?:整え|修正|直))"#, "改行"),
        Rule(#"(?:見積書|見積もり|請求書|領収書|支払い|合計)の?(見額)(?=[はがをにの])"#, "金額"),
        Rule(#"(?:資料|書類|ファイル|メール|原稿|画像|写真)を(?:[今明昨]日|今週|来週|午前中)?(?:までに)?(よくっ)(?=て(?:ください|いただ|もら|おい))"#, "送っ"),
        Rule(#"(?:前後の|文章の|発言の|文の|誤変換があれば)(分脈)(?=[をがはにでかも])"#, "文脈"),
        Rule(#"(?:室温|気温|水温|体温|温度|湿度|距離|長さ|高さ|深さ|直径|面積|寸法|血圧|タイム)を(図|諮)(?=っ[てた]|りま|る|らな)"#, "測"),
        Rule(#"(?:する|れる|せる|める|える|ける|おく|直す|行う|防ぐ|守る|出す|取る)(必用)(?=が(?:あり|ある|ない|なく)|は(?:あり|ない|なく)|性)"#, "必要"),
        Rule(#"(?:方向で|案を|導入を|採用を|日程を|対応を|対策を|購入を|移行を|変更を|方法を|計画を)(見当)(?=し[てたまな]|する)"#, "検討"),
        Rule(#"(?:申し込み|申込み|申込|応募|申請|提出|支払い?|有効|使用|賞味|消費|返却|回答|登録)の?(機嫌)(?=は|が|を|に|まで|で)"#, "期限"),
        // Explicit weekday repairs only, with a complete affirmative ending.
        // No guessing about times, amounts, recipients or tentative alternatives.
        Rule(#"(?:^|[、。！？\nはにを 　]|(?:今|来|再来|先)週の)([月火水木金土日]曜(?:日)?[、 　]*(?:いや|じゃなくて|ではなくて|訂正して)[、 　]*)(?=[月火水木金土日]曜(?:日)?(?:の(?:午前|午後)?[0-9０-９]{1,2}時(?:[0-9０-９]{1,2}分|半)?)?(?:からです|です|にします|でお願いします|にお願いします|に変更します|に変更してください)(?:[。！!\n]|$))"#, "")
    ]

    static func corrected(_ text: String, protected: [NSRange]) -> String {
        let full = NSRange(text.startIndex..., in: text)
        var edits: [(NSRange, String)] = []
        for rule in rules {
            for match in rule.pattern?.matches(in: text, range: full) ?? [] {
                let range = match.range(at: 1)
                guard !protected.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
                if rule.replacement.isEmpty, let start = Range(range, in: text)?.lowerBound {
                    // A repaired weekday must not silently contradict a stated date.
                    let clause = text[..<start].reversed().prefix { !"。！？!?\n".contains($0) }.reversed()
                    if String(clause).range(of: #"[0-9０-９一二三四五六七八九十]+(?:月|日|[/-][0-9０-９])"#, options: .regularExpression) != nil {
                        continue
                    }
                }
                edits.append((range, rule.replacement))
            }
        }
        var result = text
        var limit = full.length
        for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
            guard NSMaxRange(range) <= limit, let indices = Range(range, in: result) else { continue }
            result.replaceSubrange(indices, with: replacement)
            limit = range.location
        }
        return result
    }

    // Unlike the deterministic rules, the source word is not predetermined here.
    // Accept the model's two-kanji verb only when the pronunciation, the verb
    // construction and a nearby cue in the same clause all support it.
    private static let verbCues: [String: String] = [
        "検討": #"(?:案|方法|施策|内容|可能性|提案|方針|条件|候補|費用|計画|要望|依頼)を$"#,
        "確認": #"(?:内容|日時|書類|資料|状況|事実|手順|宛先|予定|メール)を$"#,
        "添付": #"(?:メールに|(?:ファイル|画像|書類|資料|写真)を)$"#,
        "返信": #"(?:メール|問い合わせ|メッセージ|チャット)に$"#,
        "返送": #"(?:書類|申請書|契約書|封筒)を$"#,
        "送信": #"(?:メール|メッセージ|フォーム|ファイル)を$"#,
        "変更": #"(?:日程|時間|時刻|場所|会場|設定|パスワード|予定)を(?:(?:午前|午後)?\d{1,2}時(?:\d{1,2}分|半)?に)?$"#,
        "調整": #"(?:日程|時間|明るさ|音量|スケジュール)を$"#,
        "修正": #"(?:誤字|脱字|誤り|間違い|バグ|不具合)を$"#,
        "変換": #"(?:文字|漢字|形式|フォーマット|テキスト|音声)[にを]$"#,
        "整形": #"(?:テキスト|文章|段落|ソースコード)を$"#,
        "改行": #"(?:行末|段落の終わり)で$"#,
        "翻訳": #"(?:英語|日本語|中国語|英文|和文)[にを]$"#,
        "保存": #"(?:ファイル|画像|データ|下書き)を$"#
    ]

    private static let kanjiPair = try? NSRegularExpression(
        pattern: #"^[\p{Han}&&[^〇一二三四五六七八九十百千万億兆壱弐参零年月日時分秒円不無非未否禁]]{2}$"#
    )

    static func acceptsProposal(
        from original: Substring, to candidate: Substring, after prefix: String,
        offset: Int, protected: [NSRange]
    ) -> Bool {
        guard let previous = prefix.last, "のをにへでと".contains(previous),
              !protected.contains(where: { $0.location < offset + 2 && NSMaxRange($0) > offset })
        else { return false }
        let from = String(original.prefix(2))
        let to = String(candidate.prefix(2))
        guard [from, to].allSatisfy({ word in
            word.utf16.count == 2 && kanjiPair?.firstMatch(in: word, range: NSRange(location: 0, length: 2)) != nil
        }), let targetReading = wordReading(to) else { return false }

        let suffix = original.dropFirst(2)
        let verb = ["する", "して", "した", "しま", "しな", "しよ"].contains(where: suffix.hasPrefix)
        if let reading = wordReading(from) {
            // Two valid words can have very different meanings. Require a
            // matching verb and its immediate object, not a distant keyword.
            guard reading == targetReading, verb, let cue = verbCues[to] else { return false }
            return String(prefix.suffix(28)).range(of: cue, options: .regularExpression) != nil
        }

        // Some recognition errors are not words at all. Only consider changing
        // one kanji inside an action (e.g. 原稿の校成をお願いします). Require
        // the reading of the changed character at the same end of the compound.
        let action = ["をお願", "を依頼", "を待", "を進め", "を行", "が必要", "が完了", "を済ま",
                      "方法", "手順", "作業", "条件", "結果", "期間", "期限", "状況", "手続"]
        guard (previous == "の" && action.contains(where: suffix.hasPrefix)) || (previous == "を" && verb),
              !["さんの", "様の", "氏の", "名前の", "氏名の", "店名の", "社名の"].contains(where: prefix.hasSuffix)
        else { return false }
        let changingFirst = from.last == to.last
        guard changingFirst != (from.first == to.first) else { return false }
        let changed = changingFirst ? String(from.prefix(1)) : String(from.suffix(1))
        guard let sound = wordReading(changed), sound.count >= 2, targetReading.count >= sound.count + 2 else {
            return false
        }
        return changingFirst ? targetReading.hasPrefix(sound) : targetReading.hasSuffix(sound)
    }

    private static func wordReading(_ word: String) -> String? {
        let range = CFRange(location: 0, length: word.utf16.count)
        guard let tokenizer = CFStringTokenizerCreate(
            nil, word as CFString, range, kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale
        ), CFStringTokenizerAdvanceToNextToken(tokenizer) != [],
           CFStringTokenizerGetCurrentTokenRange(tokenizer).length == range.length,
           let reading = CFStringTokenizerCopyCurrentTokenAttribute(
               tokenizer, kCFStringTokenizerAttributeLatinTranscription
           ) as? String, !reading.isEmpty else { return nil }
        return reading
    }
}
