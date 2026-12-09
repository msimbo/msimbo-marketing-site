// Mock-only theme switcher. Not part of the live site.
(function () {
  var themes = ["registrar", "studio", "civic"];
  function apply(t) {
    if (themes.indexOf(t) < 0) t = "registrar";
    document.documentElement.setAttribute("data-theme", t);
    var btns = document.querySelectorAll(".switcher button");
    for (var i = 0; i < btns.length; i++) btns[i].setAttribute("aria-pressed", btns[i].dataset.t === t ? "true" : "false");
  }
  var saved = null;
  try { saved = localStorage.getItem("mockTheme2"); } catch (e) {}
  apply(saved || "civic");
  document.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest(".switcher button");
    if (!b) return;
    apply(b.dataset.t);
    try { localStorage.setItem("mockTheme2", b.dataset.t); } catch (e) {}
  });
})();
