/* Applies the saved theme before the first paint (a classic, blocking script in the head), so a reload does not flash
   the light theme before app.js (a deferred module) gets to set the dark one. */
(function () {
  try {
    var saved = localStorage.getItem('mkit.theme');
    if (saved) document.documentElement.dataset.theme = saved;
  } catch (e) {
    /* storage blocked: the page follows the system theme */
  }
})();
