/*
 * Apache 2.0 License
 *
 * Shows a notification and its buttons in a small window of its own.
 */

package de.appplant.cordova.plugin.localnotification;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.InsetDrawable;
import android.graphics.drawable.RippleDrawable;
import android.os.Build;
import android.os.Bundle;
import android.util.DisplayMetrics;
import android.util.Log;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import androidx.core.app.NotificationCompat;
import androidx.core.app.RemoteInput;
import androidx.core.graphics.ColorUtils;

import java.lang.ref.WeakReference;
import java.util.List;

import de.appplant.cordova.plugin.localnotification.action.Action;
import de.appplant.cordova.plugin.localnotification.action.ActionGroup;

/**
 * Opens when the user taps a notification with the option popup. Many phones show notifications without their
 * buttons at first, so users tap the notification itself. The window shows title, text and buttons above whatever
 * is on the screen, also on the lock screen, and does not start the app and its WebView.
 *
 * A button does the same as in the notification. The notification stays until then, so nothing is lost if the user
 * leaves the window without an answer.
 */
public class PopupActivity extends Activity {

    private static final String TAG = "PopupActivity";

    private static final int BLUE = 0xFF1967D2, RED = 0xFFC5221F;

    /** The window that is open. */
    private static volatile WeakReference<PopupActivity> current = new WeakReference<>(null);

    /** What the window shows, null after the answer. */
    private LocalNotificationRequest notification;

    private TextView titleView, textView;

    private LinearLayout buttons;

    /** What the buttons were created from. */
    private String buttonOptions;

    /** The two places for the buttons, see placeButtons(). */
    private ViewGroup scrolledArea, fixedArea;

    /**
     * Keeps an open window in step with its notification. Can be called on any thread.
     * @param isShown false if the notification was removed
     */
    static void sync(int notificationId, boolean isShown) {
        PopupActivity popup = current.get();
        if (popup == null || popup.isFinishing() || popup.getNotificationId() != notificationId) return;
        popup.runOnUiThread(isShown ? () -> popup.load(false) : popup::finish);
    }

    @Override
    public void onCreate(Bundle savedInstanceState) {
        if (isNight()) setTheme(android.R.style.Theme_Material_Dialog_NoActionBar_MinWidth);
        super.onCreate(savedInstanceState);

        // An accidental touch must not look like an answer. The back gesture closes the window.
        setFinishOnTouchOutside(false);
        createViews();

        // Before the notification is read, so that no change of it is missed
        current = new WeakReference<>(this);
        load(savedInstanceState == null);
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        placeButtons();
    }

    private int getNotificationId() {
        return getIntent().getIntExtra(LocalNotificationRequest.EXTRA_ID, -1);
    }

    private LocalNotificationRequest getShownNotification() {
        return LocalNotificationRequest.getShown(getApplicationContext(), getNotificationId());
    }

    /**
     * Take over the texts and buttons of the notification, or close the window if it has no buttons anymore.
     * @param isTap if the user has just tapped the notification
     */
    private void load(boolean isTap) {
        LocalNotificationRequest shown = getShownNotification();
        ActionGroup group = shown == null ? null : shown.getPopupActions();

        if (group == null) {
            Log.w(TAG, "No notification with buttons, id=" + getNotificationId());
            // JavaScript has removed the action group in the meantime
            if (shown != null && isTap) shown.handleClick();
            finish();
            return;
        }

        notification = shown;
        Options options = shown.getOptions();

        // The setting androidLockscreen: false is also valid for the window
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(options.getVisibility() == NotificationCompat.VISIBILITY_PUBLIC);
        }

        setTitle(options.getTitle());
        titleView.setText(options.getTitle());
        textView.setText(options.getText());
        textView.setVisibility(options.getText().isEmpty() ? View.GONE : View.VISIBLE);

        // Keep the buttons if only the text has changed, otherwise a tap at this moment would get lost
        String newOptions = options.getColor() + " " + group;
        if (!newOptions.equals(buttonOptions)) {
            buttonOptions = newOptions;
            createButtons(group.getActions(), options.getColor());
        }
    }

    /**
     * The user has tapped a button.
     * @param text what the user has typed or chosen, null for a plain button
     */
    private void onTap(Action action, CharSequence text) {
        LocalNotificationRequest question = notification;

        if (action.isAuthRequired()) {
            unlock(() -> answer(question, action, text), () -> { });
        } else {
            answer(question, action, text);
        }
    }

    private void answer(LocalNotificationRequest question, Action action, CharSequence text) {
        // Second tap on a button
        if (notification == null || isFinishing()) return;

        LocalNotificationRequest shown = getShownNotification();

        // Another question has replaced this one, for example while the user entered the PIN
        if (shown == null || !shown.getOptions().getJSON().toString().equals(question.getOptions().getJSON().toString())) {
            load(false);
            return;
        }

        Intent intent = new Intent();
        if (text != null) {
            Bundle input = new Bundle();
            input.putCharSequence(action.getId(), text);
            RemoteInput.addResultsToIntent(new RemoteInput[] { action.buildRemoteInput() }, intent, input);
        }

        // From now on the window does not follow the notification: the answer removes it, but only an open window can unlock
        notification = null;
        current.clear();
        action.answer(intent, shown);

        if (action.isLaunch()) {
            // The answer did not wait for the PIN, the app has to
            unlock(() -> { LocalNotification.launchApp(getApplicationContext()); finish(); }, this::finish);
        } else {
            finish();
        }
    }

    /** Runs onSuccess at once if the device is not locked, otherwise after the user has unlocked it. */
    private void unlock(Runnable onSuccess, Runnable onCancel) {
        KeyguardManager keyguard = (KeyguardManager) getSystemService(Context.KEYGUARD_SERVICE);

        // Before Android 8 the user has to unlock the device to open the window
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || !keyguard.isKeyguardLocked()) {
            onSuccess.run();
            return;
        }

        keyguard.requestDismissKeyguard(this, new KeyguardManager.KeyguardDismissCallback() {
            @Override
            public void onDismissSucceeded() { onSuccess.run(); }

            @Override
            public void onDismissCancelled() { onCancel.run(); }

            @Override
            public void onDismissError() { onCancel.run(); }
        });
    }

    private void createViews() {
        titleView = createText(20);
        titleView.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        textView = createText(17);
        buttons = createColumn();

        LinearLayout text = createColumn();
        text.addView(titleView);
        add(text, textView, 8);
        scrolledArea = text;
        fixedArea = new ScrollView(this);

        ScrollView textArea = new ScrollView(this);
        textArea.addView(text);
        // Always show that there is more below
        textArea.setScrollbarFadingEnabled(false);

        LinearLayout root = createColumn();
        root.setPadding(dp(24), dp(24), dp(24), dp(24));
        // Only the text gets smaller if there is not enough room
        root.addView(textArea, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        root.addView(fixedArea);
        setContentView(root);

        getWindow().setBackgroundDrawable(new InsetDrawable(createShape(isNight() ? 0xFF2D2E31 : Color.WHITE, 24), dp(16)));
    }

    private void createButtons(List<Action> actions, int notificationColor) {
        // Opaque, also if androidColor has a part for the transparency
        int normalColor = notificationColor == NotificationCompat.COLOR_DEFAULT ? BLUE : notificationColor | 0xFF000000;
        buttons.removeAllViews();

        for (Action action : actions) {
            int color = action.isDecline() ? RED : normalColor;

            if (!action.isInput()) {
                addButton(action.getTitle(), color).setOnClickListener(view -> onTap(action, null));
                continue;
            }

            RemoteInput input = action.buildRemoteInput();
            if (input.getChoices() != null) {
                for (CharSequence choice : input.getChoices()) {
                    addButton(choice, color).setOnClickListener(view -> onTap(action, choice));
                }
            }
            if (input.getAllowFreeFormInput()) {
                EditText field = createField(input.getLabel());
                add(buttons, field, 12);
                addButton(action.getTitle(), color).setOnClickListener(view -> {
                    if (field.length() > 0) onTap(action, field.getText().toString()); else openKeyboard(field);
                });
            }
        }

        placeButtons();
    }

    /**
     * The buttons stay visible below a long text. If they need more than half of the screen, for example in landscape,
     * there would be no room for the text, so they scroll with it.
     */
    private void placeButtons() {
        DisplayMetrics screen = getResources().getDisplayMetrics();
        buttons.measure(View.MeasureSpec.makeMeasureSpec(screen.widthPixels / 2, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));

        ViewGroup previous = (ViewGroup) buttons.getParent();
        ViewGroup area = buttons.getMeasuredHeight() > screen.heightPixels / 2 ? scrolledArea : fixedArea;
        if (area == previous) return;
        if (previous != null) previous.removeView(buttons);
        area.addView(buttons, new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
    }

    private EditText createField(CharSequence hint) {
        EditText field = new EditText(this);
        field.setHint(hint);
        field.setTextSize(17);
        field.setMinHeight(dp(48));
        return field;
    }

    private void openKeyboard(EditText field) {
        field.requestFocus();
        ((InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE)).showSoftInput(field, 0);
    }

    private Button addButton(CharSequence title, int color) {
        int textColor = ColorUtils.calculateContrast(Color.WHITE, color) >= 3 ? Color.WHITE : Color.BLACK;
        Button button = new Button(this);
        button.setText(title);
        button.setTextSize(17);
        button.setTextColor(textColor);
        button.setAllCaps(false);
        button.setMinHeight(dp(52));
        button.setStateListAnimator(null);
        button.setBackground(new RippleDrawable(
            ColorStateList.valueOf(ColorUtils.setAlphaComponent(textColor, 60)), createShape(color, 14), null));
        add(buttons, button, 12);
        return button;
    }

    private TextView createText(int size) {
        TextView view = new TextView(this);
        view.setTextSize(size);
        view.setTextColor(isNight() ? 0xFFF1F3F4 : 0xFF202124);
        return view;
    }

    private LinearLayout createColumn() {
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        return column;
    }

    private void add(LinearLayout column, View view, int marginTop) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        params.topMargin = dp(marginTop);
        column.addView(view, params);
    }

    private GradientDrawable createShape(int color, int radius) {
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(color);
        shape.setCornerRadius(dp(radius));
        return shape;
    }

    private boolean isNight() {
        return (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }
}
