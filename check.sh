#!/bin/bash
# PS5 restock watcher. Alerts (ntfy push + optional macOS) when a target is in stock at/under its max price.
# Usage: NTFY_TOPIC=... [TEST_ALERT=true] [MAC=1] ./check.sh
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
hits=""; hit_url=""; parsed=0; failed=""

# name|type|max_price_cents|url
#  sony   = PlayStation store page; any SKU on page with stockLevelStatus != OUT_OF_STOCK and price <= max
#  jsonld = single-product page; first schema.org price + availability
TARGETS=(
"Sony NL Astro Bot|sony|55000|https://www.playstation.com/nl-nl/ps5/ghost-of-yotei-limited-edition-bundle-black/product/astro-bot-bundle/"
"Sony NL refurb Slim|sony|55000|https://www.playstation.com/nl-nl/ps5/certified-refurbished-ps5-slim/"
"Sony DE (ships DE only) Digital+Astro|sony|50000|https://www.playstation.com/api/pdp-redirect/?locale=de-de&id=PSD001-PSDE01834_87-PS5DIGITAL45YE5E"
"Wehkamp Slim Digital|jsonld|65000|https://www.wehkamp.nl/sony-playstation-5-console-digital-edition-slim-17206985/"
"Wehkamp Slim Disc|jsonld|65000|https://www.wehkamp.nl/sony-playstation-5-console-slim-17206979/"
"Intertoys Slim + Astro Bot|jsonld|65000|https://www.intertoys.nl/ps5-slim-plus-astro-bot"
"Intertoys Slim Disc|jsonld|65000|https://www.intertoys.nl/ps5-slim"
"Coolblue Slim Digital|jsonld|65000|https://www.coolblue.nl/product/941836"
"Coolblue Slim Disc|jsonld|65000|https://www.coolblue.nl/product/941835"
)

for t in "${TARGETS[@]}"; do
  IFS='|' read -r name type max url <<< "$t"
  f="$TMP/page.html"
  code=$(curl -sL --compressed --max-time 30 -A "$UA" -H "Accept-Language: nl-NL,nl;q=0.9" -o "$f" -w "%{http_code}" "$url")
  if [ "$code" != "200" ] || [ ! -s "$f" ]; then failed="$failed [$name:$code]"; echo "FAIL $name ($code)"; continue; fi
  if [ "$type" = "sony" ]; then
    rows=$(grep -oE 'price\\?":[0-9]+\},\\?"stockLevelStatus\\?":\\?"[A-Z_]+' "$f" | sed -E 's/^[^0-9]*([0-9]+).*"([A-Z_]+)$/\1 \2/' | sort -u)
  else
    flat=$(tr -d '\n' < "$f")
    price=$(printf '%s' "$flat" | grep -oE '"price": *"?[0-9]+(\.[0-9]+)?' | head -1 | grep -oE '[0-9]+(\.[0-9]+)?$')
    avail=$(printf '%s' "$flat" | grep -oE '"availability": *"https?:\\?/\\?/schema.org\\?/[A-Za-z]+' | head -1 | grep -oE '[A-Za-z]+$')
    rows=""; [ -n "$price" ] && [ -n "$avail" ] && rows="$(printf '%.0f' "$(echo "$price*100" | bc)") $avail"
  fi
  if [ -z "$rows" ]; then failed="$failed [$name:noparse]"; echo "NOPARSE $name"; continue; fi
  parsed=1
  while read -r p s; do
    echo "$name: €$((p/100)).$(printf '%02d' $((p%100))) $s"
    instock=0
    case "$s" in OUT_OF_STOCK|OutOfStock|SoldOut|Discontinued|PreOrder|NOT_AVAILABLE) ;; *) instock=1 ;; esac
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
