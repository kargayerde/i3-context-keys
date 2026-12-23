/* Presses keys as if on a physical keyboard, unlike xdotool, whose keys belong to a virtual one.
 * Usage: press-keys DEVICE_ID (+KEYCODE | -KEYCODE | MILLISECONDS)... */
#include <X11/Xlib.h>
#include <X11/extensions/XInput.h>
#include <X11/extensions/XTest.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    Display *display = XOpenDisplay(NULL);
    if (!display || argc < 2)
        return 1;
    XDevice *keyboard = XOpenDevice(display, atoi(argv[1]));
    if (!keyboard)
        return 1;
    for (int i = 2; i < argc; i++) {
        char *step = argv[i];
        if (step[0] == '+' || step[0] == '-')
            XTestFakeDeviceKeyEvent(display, keyboard, atoi(step + 1), step[0] == '+', NULL, 0, 0);
        else
            usleep(atoi(step) * 1000);
        XSync(display, False);
    }
    return 0;
}
