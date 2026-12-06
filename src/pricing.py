def discount(price, percent):
    """Return the price after a discount given in percent."""
    return price - price * percent / 100


def read_prices(path):
    """Read one price per line from a file."""
    f = open(path)
    return [float(line) for line in f.readlines()[1:]]
