package app.pillowcast.pillowcast.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Login
import androidx.compose.material.icons.automirrored.rounded.Logout
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.Phase
import kotlinx.coroutines.launch

/** Starting up, signing in, and anything that went wrong before the libraries appear. */
@Composable
fun SignInScreen() {
    val app = LocalUi.current.app
    Box(Modifier.fillMaxSize().background(Look.current.background).safeDrawingPadding(), Alignment.Center) {
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(32.dp).widthIn(max = 480.dp),
            Arrangement.spacedBy(14.dp),
            Alignment.CenterHorizontally,
        ) {
            key(app.phase, app.linkCode) {
                when (app.phase) {
                    Phase.AWAITING_APPROVAL -> app.linkCode?.let { TVCode(it) } ?: Waiting()
                    Phase.STARTING, Phase.LOADING -> StatusMessage(app.message.ifEmpty { "Starting…" }, loading = true)
                    Phase.FAILED -> Failed()
                    else -> Welcome()
                }
            }
        }
    }
}

@Composable
private fun Welcome() {
    val ui = LocalUi.current
    Logo(96.dp)
    Text("Pillowcast", Modifier.padding(top = 12.dp), fontSize = 36.sp, fontWeight = Heavy)
    Text("Your Plex library, made for falling asleep to a show.", color = Subtle, fontSize = 16.sp, textAlign = TextAlign.Center)
    PrimaryButton("Sign in with Plex", Icons.AutoMirrored.Rounded.Login, Modifier.padding(top = 20.dp).focusNow()) { ui.app.signIn(ui.isTV) }
    Text(
        if (ui.isTV) "You'll get a code to enter at plex.tv/link on your phone or computer."
        else "You sign in on plex.tv in your browser, so Pillowcast never sees your password.",
        color = Faint,
        style = Small,
        textAlign = TextAlign.Center,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Waiting() {
    val app = LocalUi.current.app
    val context = LocalContext.current
    Logo(72.dp)
    CircularProgressIndicator(Modifier.size(26.dp), strokeWidth = 2.5.dp)
    Text("Finish signing in on plex.tv", fontSize = 20.sp, fontWeight = Bold)
    Text(
        "Your browser opened the Plex sign-in page. Pillowcast continues on its own once you're signed in.",
        color = Subtle,
        textAlign = TextAlign.Center,
    )
    FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        app.authURL?.let { url ->
            SecondaryButton("Copy Sign-in Link", Icons.Rounded.ContentCopy) {
                val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
                clipboard.setPrimaryClip(android.content.ClipData.newPlainText("Plex sign-in", url))
                app.notice("Copied. Paste it into your browser.")
            }
        }
        SecondaryButton("Cancel", Icons.Rounded.Close, onClick = app::cancelSignIn)
    }
}

@Composable
private fun TVCode(code: String) {
    val app = LocalUi.current.app
    Logo(72.dp)
    Text("On your phone or computer, go to", color = Subtle, fontSize = 18.sp)
    Text("plex.tv/link", color = Look.current.accent, fontSize = 30.sp, fontWeight = Heavy)
    Text("and enter this code:", color = Subtle, fontSize = 18.sp)
    Text(
        code,
        Modifier.background(Card, RoundedCornerShape(16.dp)).padding(horizontal = 28.dp, vertical = 12.dp),
        fontSize = 50.sp,
        letterSpacing = 12.sp,
        fontWeight = Heavy,
    )
    SecondaryButton("Cancel", Icons.Rounded.Close, Modifier.focusNow(), onClick = app::cancelSignIn)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Failed() {
    val ui = LocalUi.current
    val app = ui.app
    Icon(Icons.Rounded.CloudOff, null, Modifier.size(56.dp), Faint)
    Text(app.message, fontSize = 16.sp, textAlign = TextAlign.Center)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        PrimaryButton("Try Again", Icons.Rounded.Refresh, Modifier.focusNow()) {
            if (app.isSignedIn) app.scope.launch { app.loadServers() } else app.signIn(ui.isTV)
        }
        if (app.isSignedIn) SecondaryButton("Sign Out", Icons.AutoMirrored.Rounded.Logout, onClick = app::signOut)
    }
}
