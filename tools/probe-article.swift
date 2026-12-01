// SPDX-License-Identifier: MPL-2.0
import Foundation
import JavaScriptCore
let context = JSContext()!
context.exceptionHandler = { _, value in print(value?.toString() ?? "JS error") }
context.evaluateScript(try String(contentsOfFile: "apps/macos/Sight/ThirdParty/Marked/marked.umd.js", encoding: .utf8))
let js = #"""
const paragraph = "The project published a change to the reading view. ".repeat(8);
const source = (paragraph + "\n\n").repeat(2050) + "# Release summary\n\n```mermaid\nflowchart LR\n  Draft --> Published\n```";
function profile(mode) {
  const lexer = new marked.Lexer({gfm:true});
  const times = {};
  const tokenizer = lexer.tokenizer;
  if(mode==="bounded-paragraph") {
    lexer.options.extensions={block:[function(src, tokens) {
      if(!this.lexer.state.top || (tokens.length && tokens[tokens.length-1].type !== "space")) return;
      const first = src.charCodeAt(0);
      if (!(first >= 65 && first <= 90 || first >= 97 && first <= 122)) return;
      const end = src.indexOf("\n");
      if(end < 0 || src[end+1] !== "\n") return;
      return this.lexer.tokenizer.paragraph(src.slice(0,end));
    }]};
  }
  for(const method of Object.getOwnPropertyNames(marked.Tokenizer.prototype)) {
    if(method==="constructor" || method==="paragraph") continue;
    const original=tokenizer[method];
    tokenizer[method]=function(...args) {
      const t=Date.now(); const r=original.apply(this,args); times[method]=(times[method]||0)+Date.now()-t; return r;
    };
  }
  const t=Date.now(); const result=lexer.lex(source);
  return [mode,Date.now()-t,result.length,Object.entries(times).sort((a,b)=>b[1]-a[1]).slice(0,6)];
}
"""#
context.evaluateScript(js)
for mode in ["baseline", "bounded-paragraph"] {
  print(context.evaluateScript("JSON.stringify(profile('\(mode)'))")?.toString() ?? "no result")
}
