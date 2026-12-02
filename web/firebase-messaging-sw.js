// The Firebase SDK registers this worker under its dedicated messaging scope.
importScripts("./bakery-firebase-config.js");
if (self.bakeryFirebaseConfig?.projectId) {
  importScripts("https://www.gstatic.com/firebasejs/12.19.0/firebase-app-compat.js");
  importScripts("https://www.gstatic.com/firebasejs/12.19.0/firebase-messaging-compat.js");
  firebase.initializeApp(self.bakeryFirebaseConfig);
  firebase.messaging();
}
