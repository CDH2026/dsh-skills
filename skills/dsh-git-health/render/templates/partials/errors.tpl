{{#errors}}
{{#hasErrors}}
<section id="errors" class="block" aria-labelledby="err-h">
  <h2 id="err-h" class="bl">{{summaryLine}}</h2>
  {{#items}}
  <div class="notice {{cls}}">
    <p class="ntitle"><span aria-hidden="true">{{sym}}</span> {{title}}</p>
    <p class="ndetail">{{detail}}</p>
    <p class="naction">建议：{{suggestion}}</p>
  </div>
  {{/items}}
</section>
{{/hasErrors}}
{{/errors}}
