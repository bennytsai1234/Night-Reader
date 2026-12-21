# 網域掃描與更新說明檢查共用的頂級網域清單（tool/host_scan.sh、tool/changelog.sh）。
# 收真實網站常用的頂級網域；同時是常見副檔名的（sh、md、so、py、rs、pl）不收，
# 不然檔名會被當成網域。看到漏抓的頂級網域就加在這裡，兩道檢查一起生效。
host_tlds='com|net|org|io|cn|tw|cc|vip|top|dev|app|ai|me|info|xyz|club|site|online|co|hk|jp|kr|sg|la|ink|pro|fun|wiki|shop|ltd|tv|biz|us|uk|de|ru|mobi|asia|icu|buzz|cyou|life|live|space|store|tech|website|win|cfd|one|link|work|cloud|xin|fit|pw|ws|to|im|gg|ly|moe|blog|page|news|world|today|zone|best|lol|wang|ren|red|kim|bid|xn--[a-z0-9]+'
