import Foundation

/// The words the SDK says over a flow, in the device's language, English when there is no such.
enum FlowMessages {
    struct Words {
        let pendingTitle: String
        let pending: String
        let nothingToRestore: String
        let failed: String
        let retry: String
        let cancel: String
        let done: String
        let close: String
        let back: String
        let restore: String
    }

    static func words(for languages: [String] = Locale.preferredLanguages) -> Words {
        guard let first = languages.first else { return english }
        let parts = first.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        switch parts.first?.lowercased() {
        case "zh":
            let isTraditional = parts.contains("Hant") || (!parts.contains("Hans") && !Set(parts).isDisjoint(with: ["TW", "HK", "MO"]))
            return table[isTraditional ? "zh-Hant" : "zh-Hans"] ?? english
        case "no", "nn":
            return table["nb"] ?? english
        case let language:
            return language.flatMap { table[$0] } ?? english
        }
    }

    static func name(of purpose: FlowNode.Purpose) -> String {
        let words = words()
        switch purpose {
        case .close: return words.close
        case .back: return words.back
        case .restore: return words.restore
        }
    }
}

private extension FlowMessages {
    static let english = Words(
        pendingTitle: "Purchase pending", pending: "Your purchase is waiting for approval.",
        nothingToRestore: "No purchases found", failed: "Something went wrong", retry: "Try Again",
        cancel: "Cancel", done: "OK", close: "Close", back: "Back", restore: "Restore Purchases"
    )

    static func words(_ all: String...) -> Words {
        Words(
            pendingTitle: all[0], pending: all[1], nothingToRestore: all[2], failed: all[3], retry: all[4],
            cancel: all[5], done: all[6], close: all[7], back: all[8], restore: all[9]
        )
    }

    static let table: [String: Words] = [
        "en": english,
        "ar": words("عملية الشراء معلّقة", "عملية الشراء في انتظار الموافقة.", "لم يتم العثور على مشتريات", "حدث خطأ ما", "إعادة المحاولة", "إلغاء", "حسنًا", "إغلاق", "رجوع", "استعادة المشتريات"),
        "cs": words("Nákup čeká", "Nákup čeká na schválení.", "Žádné nákupy nenalezeny", "Něco se pokazilo", "Zkusit znovu", "Zrušit", "OK", "Zavřít", "Zpět", "Obnovit nákupy"),
        "da": words("Køb afventer", "Dit køb venter på godkendelse.", "Ingen køb fundet", "Noget gik galt", "Prøv igen", "Annuller", "OK", "Luk", "Tilbage", "Gendan køb"),
        "de": words("Kauf ausstehend", "Dein Kauf wartet auf Genehmigung.", "Keine Käufe gefunden", "Etwas ist schiefgelaufen", "Erneut versuchen", "Abbrechen", "OK", "Schließen", "Zurück", "Käufe wiederherstellen"),
        "el": words("Η αγορά εκκρεμεί", "Η αγορά σας περιμένει έγκριση.", "Δεν βρέθηκαν αγορές", "Κάτι πήγε στραβά", "Δοκιμή ξανά", "Ακύρωση", "OK", "Κλείσιμο", "Πίσω", "Επαναφορά αγορών"),
        "es": words("Compra pendiente", "Tu compra está pendiente de aprobación.", "No se encontraron compras", "Algo salió mal", "Reintentar", "Cancelar", "OK", "Cerrar", "Atrás", "Restaurar compras"),
        "fi": words("Osto odottaa", "Ostoksesi odottaa hyväksyntää.", "Ostoksia ei löytynyt", "Jokin meni pieleen", "Yritä uudelleen", "Kumoa", "OK", "Sulje", "Takaisin", "Palauta ostokset"),
        "fr": words("Achat en attente", "Votre achat est en attente d’approbation.", "Aucun achat trouvé", "Une erreur s’est produite", "Réessayer", "Annuler", "OK", "Fermer", "Retour", "Restaurer les achats"),
        "he": words("הרכישה ממתינה", "הרכישה שלך ממתינה לאישור.", "לא נמצאו רכישות", "משהו השתבש", "ניסיון חוזר", "ביטול", "אישור", "סגירה", "חזרה", "שחזור רכישות"),
        "hi": words("ख़रीदारी लंबित है", "आपकी ख़रीदारी स्वीकृति की प्रतीक्षा में है।", "कोई ख़रीदारी नहीं मिली", "कुछ गड़बड़ हो गई", "फिर से कोशिश करें", "रद्द करें", "ठीक है", "बंद करें", "वापस", "ख़रीदारी पुनर्स्थापित करें"),
        "hu": words("Függő vásárlás", "A vásárlás jóváhagyásra vár.", "Nem található vásárlás", "Hiba történt", "Újra", "Mégsem", "OK", "Bezárás", "Vissza", "Vásárlások visszaállítása"),
        "id": words("Pembelian tertunda", "Pembelian Anda menunggu persetujuan.", "Tidak ada pembelian", "Terjadi kesalahan", "Coba Lagi", "Batal", "OK", "Tutup", "Kembali", "Pulihkan Pembelian"),
        "it": words("Acquisto in sospeso", "Il tuo acquisto è in attesa di approvazione.", "Nessun acquisto trovato", "Qualcosa è andato storto", "Riprova", "Annulla", "OK", "Chiudi", "Indietro", "Ripristina acquisti"),
        "ja": words("購入は保留中です", "購入は承認待ちです。", "購入が見つかりません", "問題が発生しました", "再試行", "キャンセル", "OK", "閉じる", "戻る", "購入を復元"),
        "ko": words("구입 대기 중", "구입 승인을 기다리고 있습니다.", "구입 내역이 없습니다", "문제가 발생했습니다", "다시 시도", "취소", "확인", "닫기", "뒤로", "구입 항목 복원"),
        "ms": words("Pembelian belum selesai", "Pembelian anda sedang menunggu kelulusan.", "Tiada pembelian ditemui", "Sesuatu telah berlaku", "Cuba Lagi", "Batal", "OK", "Tutup", "Kembali", "Pulihkan Pembelian"),
        "nb": words("Kjøp venter", "Kjøpet ditt venter på godkjenning.", "Fant ingen kjøp", "Noe gikk galt", "Prøv igjen", "Avbryt", "OK", "Lukk", "Tilbake", "Gjenopprett kjøp"),
        "nl": words("Aankoop in behandeling", "Je aankoop wacht op goedkeuring.", "Geen aankopen gevonden", "Er is iets misgegaan", "Opnieuw", "Annuleer", "OK", "Sluit", "Terug", "Herstel aankopen"),
        "pl": words("Zakup oczekuje", "Twój zakup czeka na zatwierdzenie.", "Nie znaleziono zakupów", "Coś poszło nie tak", "Spróbuj ponownie", "Anuluj", "OK", "Zamknij", "Wstecz", "Przywróć zakupy"),
        "pt": words("Compra pendente", "Sua compra está aguardando aprovação.", "Nenhuma compra encontrada", "Algo deu errado", "Tentar novamente", "Cancelar", "OK", "Fechar", "Voltar", "Restaurar compras"),
        "ro": words("Achiziție în așteptare", "Achiziția ta așteaptă aprobarea.", "Nu s-au găsit achiziții", "Ceva nu a mers bine", "Reîncearcă", "Anulați", "OK", "Închideți", "Înapoi", "Restaurați achizițiile"),
        "ru": words("Покупка ожидает", "Покупка ждёт одобрения.", "Покупки не найдены", "Что-то пошло не так", "Повторить", "Отменить", "OK", "Закрыть", "Назад", "Восстановить покупки"),
        "sv": words("Köp väntar", "Ditt köp väntar på godkännande.", "Inga köp hittades", "Något gick fel", "Försök igen", "Avbryt", "OK", "Stäng", "Tillbaka", "Återställ köp"),
        "th": words("กำลังรอดำเนินการซื้อ", "การซื้อของคุณกำลังรอการอนุมัติ", "ไม่พบรายการซื้อ", "มีบางอย่างผิดพลาด", "ลองอีกครั้ง", "ยกเลิก", "ตกลง", "ปิด", "ย้อนกลับ", "กู้คืนรายการซื้อ"),
        "tr": words("Satın alma beklemede", "Satın alma işleminiz onay bekliyor.", "Satın alma bulunamadı", "Bir sorun oluştu", "Tekrar Dene", "Vazgeç", "Tamam", "Kapat", "Geri", "Satın Alımları Geri Yükle"),
        "uk": words("Покупка очікує", "Покупка чекає на схвалення.", "Покупок не знайдено", "Щось пішло не так", "Повторити", "Скасувати", "OK", "Закрити", "Назад", "Відновити покупки"),
        "vi": words("Đang chờ mua hàng", "Giao dịch mua của bạn đang chờ phê duyệt.", "Không tìm thấy giao dịch mua", "Đã xảy ra lỗi", "Thử lại", "Hủy", "OK", "Đóng", "Quay lại", "Khôi phục giao dịch mua"),
        "zh-Hans": words("购买待处理", "你的购买正在等待批准。", "未找到购买项目", "出了点问题", "重试", "取消", "好", "关闭", "返回", "恢复购买"),
        "zh-Hant": words("購買待處理", "你的購買正在等待批准。", "找不到購買項目", "發生問題", "再試一次", "取消", "好", "關閉", "返回", "回復購買")
    ]
}
