#!/bin/bash
# PS5 restock watcher (NL delivery only). Alerts (ntfy push + optional macOS)
# when a target is in stock at/under its max price.
# Usage: NTFY_TOPIC=... [TEST_ALERT=true] [MAC=1] ./check.sh
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
hits=""; hit_url=""; parsed=0; failed=""

# name|type|max_price_cents|url
#  sony   = PlayStation store page; any SKU with stockLevelStatus != OUT_OF_STOCK and price <= max
#  jsonld = single-product page; first schema.org price + availability
#  mm     = MediaMarkt; redirect = own offer offline; otherwise offer must be sold by MediaMarkt
#  amazon = Amazon.nl; must be sold by Amazon itself
TARGETS=(
"Sony NL Astro Bot|sony|55000|https://www.playstation.com/nl-nl/ps5/ghost-of-yotei-limited-edition-bundle-black/product/astro-bot-bundle/"
"Sony NL refurb Slim|sony|55000|https://www.playstation.com/nl-nl/ps5/certified-refurbished-ps5-slim/"
"Wehkamp Slim Digital|jsonld|65000|https://www.wehkamp.nl/sony-playstation-5-console-digital-edition-slim-17206985/"
"Wehkamp Slim Disc|jsonld|65000|https://www.wehkamp.nl/sony-playstation-5-console-slim-17206979/"
"Intertoys Slim + Astro Bot|jsonld|65000|https://www.intertoys.nl/ps5-slim-plus-astro-bot"
"Intertoys Slim Disc|jsonld|65000|https://www.intertoys.nl/ps5-slim"
"Coolblue Slim Digital|jsonld|65000|https://www.coolblue.nl/product/941836"
"Coolblue Slim Disc|jsonld|65000|https://www.coolblue.nl/product/941835"
"MediaMarkt Slim Disc|mm|65000|https://www.mediamarkt.nl/nl/product/_sony-playstation-5-spelconsole-disc-edition-1-tb-1890165.html"
"MediaMarkt Slim Digital|mm|65000|https://www.mediamarkt.nl/nl/product/_sony-playstation-5-spelconsole-digital-edition-825-gb-1890166.html"
"Amazon.nl Slim Digital|amazon|65000|https://www.amazon.nl/dp/B0CL5KNB9M"
"Alternate Slim Digital|jsonld|65000|https://www.alternate.nl/Sony-Interactive-Entertainment/PlayStation-5-Slim-Digital-Edition-game-console/html/product/100155464"
"Alternate Slim Disc|jsonld|65000|https://www.alternate.nl/Sony-Interactive-Entertainment/PlayStation-5-Slim-E-Chassis-game-console/html/product/100155463"
"Game Mania Slim Disc|jsonld|65000|https://www.gamemania.nl/playstation-5-disc-edition-slim"
)

cents() { printf '%.0f' "$(echo "$1*100" | bc)"; }

for t in "${TARGETS[@]}"; do
  IFS='|' read -r name type max url <<< "$t"
  f="$TMP/page.html"; rows=""

  if [ "$type" = "mm" ]; then
    # MediaMarkt redirects the product URL away when its own offer is offline
    code=$(curl -s --compressed --max-time 30 -A "$UA" -H "Accept-Language: nl-NL,nl;q=0.9" -o "$f" -w "%{http_code}" "$url")
    if [ "$code" = "301" ] || [ "$code" = "302" ]; then
      rows="99999 OutOfStock"
    elif [ "$code" = "200" ]; then
      offer=$(tr -d '\n' < "$f" | grep -oE '"offers":\[\{"@type":"Offer","price":[0-9.]+.{0,400}"seller":\{"@type":"Organization","name":"[^"]*"' | head -1)
      price=$(printf '%s' "$offer" | grep -oE '"price":[0-9.]+' | head -1 | grep -oE '[0-9.]+$')
      avail=$(printf '%s' "$offer" | grep -oE 'schema.org\\?/[A-Za-z]+' | head -1 | grep -oE '[A-Za-z]+$')
      printf '%s' "$offer" | grep -qi '"name":"MediaMarkt' || avail="NotSoldByMediaMarkt"
      [ -n "$price" ] && rows="$(cents "$price") ${avail:-InStock}"
    else
      failed="$failed [$name:$code]"; echo "FAIL $name ($code)"; continue
    fi
  else
    code=$(curl -sL --compressed --max-time 30 -A "$UA" -H "Accept-Language: nl-NL,nl;q=0.9" -o "$f" -w "%{http_code}" "$url")
    if [ "$code" != "200" ] || [ ! -s "$f" ]; then failed="$failed [$name:$code]"; echo "FAIL $name ($code)"; continue; fi

    if [ "$type" = "sony" ]; then
      rows=$(grep -oE 'price\\?":[0-9]+\},\\?"stockLevelStatus\\?":\\?"[A-Z_]+' "$f" | sed -E 's/^[^0-9]*([0-9]+).*"([A-Z_]+)$/\1 \2/' | sort -u)
    elif [ "$type" = "amazon" ]; then
      if grep -q 'id="outOfStock"' "$f" || ! grep -q 'offer-display-feature-text-message">Amazon' "$f"; then
        grep -qE 'priceAmount|outOfStock|productTitle' "$f" && rows="99999 OutOfStock"
      else
        price=$(grep -oE '"priceAmount":[0-9.]+' "$f" | head -1 | grep -oE '[0-9.]+$')
        [ -n "$price" ] && rows="$(cents "$price") InStock"
      fi
    else
      flat=$(tr -d '\n' < "$f")
      price=$(printf '%s' "$flat" | grep -oE '"price": *"?[0-9]+(\.[0-9]+)?' | head -1 | grep -oE '[0-9]+(\.[0-9]+)?$')
      avail=$(printf '%s' "$flat" | grep -oE '"availability": *"(https?:\\?/\\?/schema.org\\?/)?[A-Za-z]+' | head -1 | grep -oE '[A-Za-z]+$')
      [ -n "$price" ] && [ -n "$avail" ] && rows="$(cents "$price") $avail"
    fi
  fi

  if [ -z "$rows" ]; then failed="$failed [$name:noparse]"; echo "NOPARSE $name"; continue; fi
  parsed=1
  while read -r p s; do
    if [ "$p" = "99999" ]; then echo "$name: $s"; else echo "$name: €$((p/100)).$(printf '%02d' $((p%100))) $s"; fi
    instock=0
    case "$s" in OUT_OF_STOCK|OutOfStock|SoldOut|Discontinued|PreOrder|NOT_AVAILABLE|NotSoldByMediaMarkt) ;; *) instock=1 ;; esac
    [ "$TEST_ALERT" = "true" ] && instock=1
    if [ "$instock" = 1 ] && [ "$p" -le "$max" ]; then
      [ -z "$hit_url" ] && hit_url="$url"
      hits="$hits | $name €$((p/100)).$(printf '%02d' $((p%100)))"
    fi
  done <<< "$rows"
done

echo "failed:${failed:- none}"
if [ -n "$hits" ]; then
  title="PS5 restock!"; [ "$TEST_ALERT" = "true" ] && title="TEST - PS5 restock!"
  [ -n "$NTFY_TOPIC" ] && curl -s --max-time 15 -H "Title: $title" -H "Priority: urgent" -H "Tags: video_game" \
    -H "Click: $hit_url" -d "In stock${hits} - buy now" "https://ntfy.sh/$NTFY_TOPIC" > /dev/null
  if [ "$MAC" = 1 ]; then
    osascript -e "display notification \"In stock${hits}\" with title \"$title\" sound name \"Glass\""
    open "$hit_url"
  fi
  echo "ALERT SENT${hits}"
else
  echo "No restock."
fi
[ "$parsed" = 1 ] || { echo "Nothing parsed - pages may have changed"; exit 1; }
